import 'dart:async';
import 'dart:math' as math;

import 'package:acp/models.dart';
import 'package:material_ui/material_ui.dart';

import 'glow_layer.dart';
import 'polyglot_theme.dart';

/// Programmatically maps any dynamic list of ACP reasoning effort options
/// (2, 3, 4, 5, 6+ levels across Gemini, Claude, GPT/Codex) to a continuous
/// lunar phase fraction in `[0.0, 1.0]`:
/// - `0.0` = New Moon (empty orbital outline for `off` / `none`)
/// - `~0.25` = Waxing Crescent
/// - `0.50` = First Quarter
/// - `~0.75` = Waxing Gibbous
/// - `1.0` = Full Moon
double lunarPhaseForOption(
  List<ConfigOptionChoice> options,
  String currentValue,
) {
  if (options.isEmpty) return 0.5;
  final idx = options.indexWhere((o) => o.value == currentValue);
  if (idx < 0) return 0.5;

  final val = currentValue.toLowerCase().trim();
  if (val == 'off' || val == 'none' || val == 'disabled' || val == '0') {
    return 0.0;
  }

  final hasExplicitZero = options.any((o) {
    final v = o.value.toLowerCase().trim();
    return v == 'off' || v == 'none' || v == 'disabled' || v == '0';
  });

  if (hasExplicitZero) {
    final activeOptions = options.where((o) {
      final v = o.value.toLowerCase().trim();
      return v != 'off' && v != 'none' && v != 'disabled' && v != '0';
    }).toList(growable: false);
    final activeIdx = activeOptions.indexWhere((o) => o.value == currentValue);
    if (activeIdx < 0 || activeOptions.isEmpty) return 0.5;
    if (activeOptions.length == 1) return 1.0;
    return (activeIdx + 1) / activeOptions.length;
  }

  if (options.length == 1) return 1.0;
  // Distribute smoothly from ~0.22 (crescent) up to 1.0 (full moon) for any N >= 2.
  final t = idx / (options.length - 1);
  return 0.22 + (t * 0.78);
}

/// True silver/ivory lunar phase icon that smoothly morphs its illuminated
/// crescent/gibbous phase and shimmers with moonlight when changed.
///
/// Intentionally ignores the user's red/vermilion UI accent so the moon always
/// renders in authentic celestial moonlight tones.
final class LunarPhaseIcon extends StatefulWidget {
  const LunarPhaseIcon({
    super.key,
    required this.phase,
    this.size = 14,
    this.glowActive = false,
    this.dimmed = false,
  });

  /// Illumination fraction from `0.0` (New Moon) to `1.0` (Full Moon).
  final double phase;
  final double size;

  /// Enables subtle cool-silver moonlight halo on the optional [PolyglotGlowLayer].
  final bool glowActive;

  /// Softens luminance when rendered inside an unfocused or inactive state.
  final bool dimmed;

  @override
  State<LunarPhaseIcon> createState() => _LunarPhaseIconState();
}

final class _LunarPhaseIconState extends State<LunarPhaseIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late double _fromPhase;
  late double _toPhase;

  @override
  void initState() {
    super.initState();
    _fromPhase = widget.phase.clamp(0.0, 1.0);
    _toPhase = _fromPhase;
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 340),
      value: 1.0,
    );
  }

  @override
  void didUpdateWidget(covariant LunarPhaseIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.phase.clamp(0.0, 1.0);
    if ((next - _toPhase).abs() > 0.005) {
      final current =
          _fromPhase + (_toPhase - _fromPhase) * Curves.easeInOutCubic.transform(_controller.value);
      _fromPhase = current;
      _toPhase = next;
      if (MediaQuery.disableAnimationsOf(context)) {
        _controller.value = 1.0;
      } else {
        _controller.forward(from: 0.0);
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
    final isDark = context.isDark;
    final focused = PolyglotWindowScope.isFocusedOf(context);
    final litColor = isDark
        ? const Color(0xFFEDE9DF)
        : const Color(0xFF4E5668);
    final trackColor = isDark
        ? const Color(0xFF8C95A8)
        : const Color(0xFF8A867C);
    final glowColor = isDark
        ? const Color(0xFFDDE6FA)
        : const Color(0xFFBFC7D8);

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = Curves.easeInOutCubic.transform(_controller.value);
        final phase = (_fromPhase + (_toPhase - _fromPhase) * t).clamp(0.0, 1.0);
        // Subtle moonlight shimmer wave while transitioning between levels.
        final shimmer = _controller.isAnimating
            ? math.sin(t * math.pi)
            : 0.0;
        final opacity = (widget.dimmed || !focused) ? 0.62 : 1.0;

        final icon = Opacity(
          opacity: opacity,
          child: SizedBox(
            width: widget.size,
            height: widget.size,
            child: CustomPaint(
              painter: _LunarPhasePainter(
                phase: phase,
                litColor: litColor,
                trackColor: trackColor,
                shimmer: shimmer,
              ),
            ),
          ),
        );

        // Delicate outer moonlight rim halo proportional to illumination
        // (center stays clean so lunar terminator contrast remains razor-sharp).
        final shouldGlow = widget.glowActive && !widget.dimmed && phase > 0.02;
        final steadyDark = 0.08 + (phase * 0.13);
        final steadyLight = 0.06 + (phase * 0.09);
        final shimmerBoost = shouldGlow ? shimmer : 0.0;
        return PolyglotGlowLayer(
          color: glowColor,
          active: shouldGlow,
          style: PolyglotGlowStyle.rimHalo,
          radius: widget.size * (0.58 + phase * 0.10) + (shimmerBoost * 0.8),
          darkOpacity: (steadyDark + shimmerBoost * 0.04).clamp(0.0, 0.24),
          lightOpacity: (steadyLight + shimmerBoost * 0.03).clamp(0.0, 0.17),
          child: icon,
        );
      },
    );
  }
}

final class _LunarPhasePainter extends CustomPainter {
  const _LunarPhasePainter({
    required this.phase,
    required this.litColor,
    required this.trackColor,
    required this.shimmer,
  });

  final double phase;
  final Color litColor;
  final Color trackColor;
  final double shimmer;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final r = (math.min(size.width, size.height) / 2) - 1.2;
    if (r <= 0) return;

    // Subtle lunar rim ring
    final ringPaint = Paint()
      ..color = trackColor.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25;
    canvas.drawCircle(center, r, ringPaint);

    if (phase <= 0.02) return;

    final fillPaint = Paint()
      ..color = shimmer > 0
          ? Color.lerp(litColor, const Color(0xFFFFFFFF), shimmer * 0.28)!
          : litColor
      ..style = PaintingStyle.fill;

    if (phase >= 0.99) {
      canvas.drawCircle(center, r, fillPaint);
      return;
    }

    // Waxing from right limb: right semicircle + elliptical terminator arc.
    final rx = (1.0 - 2.0 * phase).abs() * r;
    final top = Offset(center.dx, center.dy - r);
    final bottom = Offset(center.dx, center.dy + r);
    final path = Path()
      ..moveTo(top.dx, top.dy)
      ..arcToPoint(
        bottom,
        radius: Radius.circular(r),
        clockwise: true,
      )
      ..arcToPoint(
        top,
        radius: Radius.elliptical(rx < 0.01 ? 0.01 : rx, r),
        clockwise: phase >= 0.5,
      )
      ..close();
    canvas.drawPath(path, fillPaint);
  }

  @override
  bool shouldRepaint(covariant _LunarPhasePainter oldDelegate) =>
      phase != oldDelegate.phase ||
      litColor != oldDelegate.litColor ||
      trackColor != oldDelegate.trackColor ||
      shimmer != oldDelegate.shimmer;
}

/// Semantic category for ACP session modes (permission levels vs. Plan workflow).
enum ApprovalModeKind { ask, acceptEdits, auto, bypass, plan }

ApprovalModeKind approvalModeKindForId(String? modeId) {
  final lower = (modeId ?? 'default').toLowerCase().trim();
  if (lower == 'plan' || lower.contains('plan')) {
    return ApprovalModeKind.plan;
  }
  if (lower == 'bypass-permissions' ||
      lower.contains('bypass') ||
      lower.contains('full-access') ||
      lower.contains('full_access') ||
      lower.contains('yolo')) {
    return ApprovalModeKind.bypass;
  }
  if (lower == 'auto' || lower.contains('auto') || lower.contains('full')) {
    return ApprovalModeKind.auto;
  }
  if (lower.contains('accept') ||
      lower.contains('edit') ||
      lower.contains('workspace') ||
      lower == 'agent') {
    return ApprovalModeKind.acceptEdits;
  }
  return ApprovalModeKind.ask;
}

/// Maps [ApprovalModeKind] to a crisp standard Material icon matching
/// `PolyglotIcons` stroke weight and optical alignment at small desktop sizes.
IconData approvalModeIconData(ApprovalModeKind kind) => switch (kind) {
  ApprovalModeKind.ask => Icons.shield_outlined,
  ApprovalModeKind.acceptEdits => Icons.verified_user_outlined,
  ApprovalModeKind.auto => Icons.bolt_rounded,
  ApprovalModeKind.bypass => Icons.gpp_maybe_outlined,
  ApprovalModeKind.plan => Icons.checklist_rounded,
};

/// Animated permission (`Default`, `Accept edits`, `Auto`, `Bypass`) & Plan
/// workflow icon backed by standard Material Icons with a subtle kinetic
/// micro-animation whenever [kind] changes.
final class AnimatedApprovalModeIcon extends StatefulWidget {
  const AnimatedApprovalModeIcon({
    super.key,
    required this.kind,
    required this.color,
    this.size = 14,
    this.glowActive = false,
    this.glowIntensity = 1.0,
  });

  final ApprovalModeKind kind;
  final Color color;
  final double size;
  final bool glowActive;
  final double glowIntensity;

  @override
  State<AnimatedApprovalModeIcon> createState() =>
      _AnimatedApprovalModeIconState();
}

final class _AnimatedApprovalModeIconState
    extends State<AnimatedApprovalModeIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      value: 1.0,
    );
  }

  @override
  void didUpdateWidget(covariant AnimatedApprovalModeIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.kind != widget.kind) {
      if (MediaQuery.disableAnimationsOf(context)) {
        _controller.value = 1.0;
      } else {
        unawaited(_controller.forward(from: 0.0));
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
    final focused = PolyglotWindowScope.isFocusedOf(context);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = Curves.easeOutCubic.transform(_controller.value);
        // Subtle tactile pop during transition (1.0 -> 1.12 -> 1.0).
        final pulse = _controller.isAnimating
            ? 1.0 + math.sin(t * math.pi) * 0.12
            : 1.0;
        final flash = _controller.isAnimating ? math.sin(t * math.pi) : 0.0;

        final icon = Opacity(
          opacity: focused ? 1.0 : 0.62,
          child: Transform.scale(
            scale: pulse,
            child: SizedBox(
              width: widget.size,
              height: widget.size,
              child: Center(
                child: Icon(
                  approvalModeIconData(widget.kind),
                  size: widget.size + 1,
                  color: widget.color,
                ),
              ),
            ),
          ),
        );

        final baseDark = 0.17 * widget.glowIntensity;
        final baseLight = 0.11 * widget.glowIntensity;
        return PolyglotGlowLayer(
          color: widget.color,
          active: widget.glowActive,
          style: PolyglotGlowStyle.rimHalo,
          radius: widget.size * 0.68,
          darkOpacity: widget.glowActive
              ? (baseDark + (flash * 0.05)).clamp(0.0, 0.24)
              : 0.0,
          lightOpacity: widget.glowActive
              ? (baseLight + (flash * 0.04)).clamp(0.0, 0.16)
              : 0.0,
          child: icon,
        );
      },
    );
  }
}

/// Standard Plan checklist icon used uniformly for `Plan` across the composer,
/// Context Panel header, and switcher.
final class PlanRouteIcon extends StatelessWidget {
  const PlanRouteIcon({
    super.key,
    required this.color,
    this.size = 14,
  });

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: Center(
      child: Icon(
        Icons.checklist_rounded,
        size: size + 1,
        color: color,
      ),
    ),
  );
}

/// Minimal 3-primitive fake-3D animated orbiting star + planet glyph for an
/// active `"IN ORBIT"` Plan step.
///
/// - **Central Star:** active accent color (`colors.accentPrimary`)
/// - **Orbiting Planet:** contrasting cool NASA Orbit Blue (automatically
///   flips to warm Kapton Gold if the user selected NASA Orbit as their accent)
/// - **Orbital Ring:** occluded back/front tilted ellipse with painter's
///   algorithm Z-ordering and subtle perspective scale as the planet orbits
///   behind and in front of the star.
/// - Automatically pauses when the window is unfocused or reduce-motion is on.
final class OrbitingPlanNode extends StatefulWidget {
  const OrbitingPlanNode({
    super.key,
    this.size = 20,
    this.animate = true,
  });

  final double size;
  final bool animate;

  @override
  State<OrbitingPlanNode> createState() => _OrbitingPlanNodeState();
}

final class _OrbitingPlanNodeState extends State<OrbitingPlanNode>
    with SingleTickerProviderStateMixin {
  // Resting signature front-right orbital phase matching Figma (~0.62 rad).
  static const double _restingAngle = 0.62;

  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3800),
    );
  }

  void _syncAnimation(bool shouldRun) {
    if (shouldRun && !_controller.isAnimating) {
      unawaited(_controller.repeat());
    } else if (!shouldRun && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final focused = PolyglotWindowScope.isFocusedOf(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final accentId = PolyglotWindowScope.accentIdOf(context);
    final shouldRun = widget.animate && focused && !reduceMotion;
    _syncAnimation(shouldRun);

    final starColor = colors.accentPrimary;
    // Always keep the orbiting planet cleanly distinct from the central star.
    final planetColor = accentId == 'orbit'
        ? colors.accentSecondary
        : (isDark ? const Color(0xFF4B8BF5) : const Color(0xFF1E5CC7));
    final ringColor = isDark
        ? const Color(0xFFA3ABB9)
        : const Color(0xFF7D776C);

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final angle = shouldRun
              ? _restingAngle + (_controller.value * 2 * math.pi)
              : _restingAngle;
          return SizedBox(
            width: widget.size,
            height: widget.size,
            child: CustomPaint(
              painter: _Minimal3dOrbitPainter(
                angle: angle,
                starColor: starColor,
                planetColor: planetColor,
                ringColor: ringColor,
              ),
            ),
          );
        },
      ),
    );
  }
}

final class _Minimal3dOrbitPainter extends CustomPainter {
  const _Minimal3dOrbitPainter({
    required this.angle,
    required this.starColor,
    required this.planetColor,
    required this.ringColor,
  });

  final double angle;
  final Color starColor;
  final Color planetColor;
  final Color ringColor;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24.0;
    final center = Offset(size.width / 2, size.height / 2);
    const tiltRad = -24.0 * math.pi / 180.0;
    final rx = 10.0 * s;
    final ry = 3.7 * s;
    final starRadius = 4.6 * s;

    // Planet coordinates on the unrotated ellipse:
    // sin(angle) < 0 => back half (behind star), sin(angle) >= 0 => front half.
    final sinA = math.sin(angle);
    final cosA = math.cos(angle);
    final isFront = sinA >= 0;
    final localPlanet = Offset(rx * cosA, ry * sinA);
    final perspectiveScale = 0.80 + ((sinA + 1.0) * 0.16); // 0.80 back -> 1.12 front
    final planetRadius = 1.95 * s * perspectiveScale;
    final planetPaint = Paint()
      ..color = planetColor.withValues(alpha: isFront ? 1.0 : 0.72)
      ..style = PaintingStyle.fill;

    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(tiltRad);

    // 1. Back half of orbital ellipse (behind central star)
    final orbitRect = Rect.fromCenter(
      center: Offset.zero,
      width: rx * 2,
      height: ry * 2,
    );
    canvas.drawArc(
      orbitRect,
      math.pi,
      math.pi,
      false,
      Paint()
        ..color = ringColor.withValues(alpha: 0.34)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.25 * s
        ..strokeCap = StrokeCap.round,
    );

    // 2. Orbiting planet when passing BEHIND the star
    if (!isFront) {
      canvas.drawCircle(localPlanet, planetRadius, planetPaint);
    }

    // 3. Flat matte central star
    canvas.drawCircle(Offset.zero, starRadius, Paint()..color = starColor);

    // 4. Front half of orbital ellipse (sweeps cleanly in front of star)
    canvas.drawArc(
      orbitRect,
      0,
      math.pi,
      false,
      Paint()
        ..color = ringColor.withValues(alpha: 0.90)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.35 * s
        ..strokeCap = StrokeCap.round,
    );

    // 5. Orbiting planet when sweeping IN FRONT of the star
    if (isFront) {
      canvas.drawCircle(localPlanet, planetRadius, planetPaint);
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _Minimal3dOrbitPainter oldDelegate) =>
      angle != oldDelegate.angle ||
      starColor != oldDelegate.starColor ||
      planetColor != oldDelegate.planetColor ||
      ringColor != oldDelegate.ringColor;
}

/// Minimal 2-primitive completed Plan waypoint (clean matte Soyuz-teal ring +
/// crisp checkmark that optionally draws in via [PathMetric] when a step
/// transitions live into `completed`).
final class CompletedPlanNode extends StatelessWidget {
  const CompletedPlanNode({
    super.key,
    this.size = 16,
    this.animateDraw = false,
  });

  final double size;
  final bool animateDraw;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    final shouldAnimate = animateDraw && !disableAnim;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: shouldAnimate ? 0.0 : 1.0, end: 1.0),
      duration: shouldAnimate
          ? const Duration(milliseconds: 280)
          : Duration.zero,
      curve: Curves.easeOutCubic,
      builder: (context, progress, _) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _CompletedPlanNodePainter(
            strokeColor: colors.statusOk,
            fillColor: colors.statusOkSubtle,
            checkProgress: progress,
          ),
        ),
      ),
    );
  }
}

final class _CompletedPlanNodePainter extends CustomPainter {
  const _CompletedPlanNodePainter({
    required this.strokeColor,
    required this.fillColor,
    required this.checkProgress,
  });

  final Color strokeColor;
  final Color fillColor;
  final double checkProgress;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 20.0;
    final center = Offset(size.width / 2, size.height / 2);
    final r = 6.2 * s;
    canvas.drawCircle(center, r, Paint()..color = fillColor);
    canvas.drawCircle(
      center,
      r,
      Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.35 * s,
    );
    if (checkProgress <= 0.01) return;
    final check = Path()
      ..moveTo(7.4 * s, 10.2 * s)
      ..lineTo(9.1 * s, 11.9 * s)
      ..lineTo(12.7 * s, 8.2 * s);
    final drawn = checkProgress >= 0.999
        ? check
        : _extractProgress(check, checkProgress);
    canvas.drawPath(
      drawn,
      Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5 * s
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  static Path _extractProgress(Path source, double t) {
    if (t >= 0.999) return source;
    final out = Path();
    for (final metric in source.computeMetrics()) {
      out.addPath(metric.extractPath(0, metric.length * t), Offset.zero);
    }
    return out;
  }

  @override
  bool shouldRepaint(covariant _CompletedPlanNodePainter oldDelegate) =>
      strokeColor != oldDelegate.strokeColor ||
      fillColor != oldDelegate.fillColor ||
      checkProgress != oldDelegate.checkProgress;
}

/// Minimal 1-primitive pending Plan waypoint (quiet hollow orbital ring).
final class PendingPlanNode extends StatelessWidget {
  const PendingPlanNode({super.key, this.size = 16});

  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      width: size,
      height: size,
      child: Center(
        child: Container(
          width: size * 0.65,
          height: size * 0.65,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: colors.textMuted.withValues(alpha: 0.55),
              width: 1.35,
            ),
          ),
        ),
      ),
    );
  }
}

/// Smoothly animated circular orbital progress ring indicating context usage.
///
/// Shifts automatically from Soyuz turquoise (`<70%`) → Kapton gold (`70–90%`)
/// → Roscosmos red (`>90%`), with subtle optional [PolyglotGlowLayer] when elevated.
final class OrbitalContextRing extends StatelessWidget {
  const OrbitalContextRing({
    super.key,
    required this.fraction,
    this.size = 14,
  });

  final double fraction;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clamped = fraction.clamp(0.0, 1.0);
    final ringColor = clamped >= 0.9
        ? colors.statusDanger
        : (clamped >= 0.7 ? colors.accentSecondary : colors.statusOk);
    final isElevated = clamped >= 0.7;

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: clamped),
      duration: PolyglotMotion.normal(context),
      curve: PolyglotMotion.easeOut,
      builder: (context, value, _) {
        final ring = SizedBox(
          width: size,
          height: size,
          child: CustomPaint(
            painter: _OrbitalRingPainter(
              fraction: value,
              ringColor: ringColor,
              trackColor: colors.textMuted.withValues(alpha: 0.30),
            ),
          ),
        );
        return PolyglotGlowLayer(
          color: ringColor,
          active: isElevated,
          style: PolyglotGlowStyle.rimHalo,
          radius: size * 0.66,
          darkOpacity: 0.19,
          lightOpacity: 0.12,
          child: ring,
        );
      },
    );
  }
}

final class _OrbitalRingPainter extends CustomPainter {
  const _OrbitalRingPainter({
    required this.fraction,
    required this.ringColor,
    required this.trackColor,
  });

  final double fraction;
  final Color ringColor;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final strokeW = 1.8;
    final r = (math.min(size.width, size.height) - strokeW) / 2;
    if (r <= 0) return;

    canvas.drawCircle(
      center,
      r,
      Paint()
        ..color = trackColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW,
    );

    final sweep = math.max(0.04, fraction) * 2 * math.pi;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: r),
      -math.pi / 2,
      sweep,
      false,
      Paint()
        ..color = ringColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _OrbitalRingPainter oldDelegate) =>
      fraction != oldDelegate.fraction ||
      ringColor != oldDelegate.ringColor ||
      trackColor != oldDelegate.trackColor;
}
