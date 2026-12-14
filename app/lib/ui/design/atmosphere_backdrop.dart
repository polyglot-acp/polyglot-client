import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'astrodynamics_plate.dart';
import 'atmosphere_registry.dart';
import 'polyglot_theme.dart';

bool get _isFlutterTest =>
    !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

bool _builtinsRegistered = false;

void ensureBuiltinAtmospherePluginsRegistered() {
  if (_builtinsRegistered) return;
  _builtinsRegistered = true;
  AtmosphereBackdropRegistry.instance
    ..register(const _KeplerOrbitalBackdropPlugin())
    ..register(const _MinimalHaloBackdropPlugin())
    ..register(const _NoneBackdropPlugin());
}

/// Interactive wrapper that feeds live pointer state to [EmptyStateAtmosphere]
/// without blocking hit-testing or rebuilding [child], and smoothly enters
/// Ambient Observatory Mode after [ambientIdleDelay] of inactivity so the
/// entire star chart & orbital mechanics plate can be viewed unobstructed.
final class AstrodynamicsBackdropStage extends StatefulWidget {
  const AstrodynamicsBackdropStage({
    super.key,
    required this.child,
    this.active = true,
    this.remoteMode = false,
    this.pluginId,
    this.enableAmbientIdle = true,
    this.ambientIdleDelay = const Duration(seconds: 90),
    this.dimChild = true,
  });

  final Widget child;
  final bool active;
  final bool remoteMode;
  final String? pluginId;
  final bool enableAmbientIdle;
  final Duration ambientIdleDelay;

  /// When `true` (default), dims [child] directly in ambient observatory mode.
  /// Set to `false` when hoisting the stage above persistent shell chrome
  /// (title bar, sidebars) and wrap only the Hero foreground in
  /// [AmbientObservatoryFade].
  final bool dimChild;

  @override
  State<AstrodynamicsBackdropStage> createState() =>
      _AstrodynamicsBackdropStageState();
}

final class _AmbientObservatoryScope extends InheritedWidget {
  const _AmbientObservatoryScope({
    required this.dimmed,
    required this.duration,
    required super.child,
  });

  final bool dimmed;
  final Duration duration;

  static _AmbientObservatoryScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AmbientObservatoryScope>();

  @override
  bool updateShouldNotify(_AmbientObservatoryScope oldWidget) =>
      oldWidget.dimmed != dimmed || oldWidget.duration != duration;
}

/// Fades its [child] softly when the enclosing [AstrodynamicsBackdropStage]
/// enters Ambient Observatory Mode (with `dimChild: false`), keeping outer
/// shell chrome crisp and un-dimmed.
final class AmbientObservatoryFade extends StatelessWidget {
  const AmbientObservatoryFade({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = _AmbientObservatoryScope.maybeOf(context);
    if (scope == null) return child;
    return AnimatedOpacity(
      opacity: scope.dimmed ? 0.14 : 1.0,
      duration: scope.duration,
      curve: Curves.easeOutCubic,
      child: child,
    );
  }
}

final class _AstrodynamicsBackdropStageState
    extends State<AstrodynamicsBackdropStage> {
  final ValueNotifier<AtmospherePointerState> _pointer =
      ValueNotifier<AtmospherePointerState>(AtmospherePointerState.idle);
  Timer? _idleTimer;
  Timer? _hoverPeekTimer;
  bool _ambientIdle = false;
  bool _heroHovered = false;
  bool _insideHeroRegion = false;
  bool _peekReturning = false;

  static const Duration _hoverPeekDelay = Duration(milliseconds: 180);

  @override
  void initState() {
    super.initState();
    _armIdleTimer();
  }

  @override
  void didUpdateWidget(covariant AstrodynamicsBackdropStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active ||
        oldWidget.enableAmbientIdle != widget.enableAmbientIdle ||
        oldWidget.ambientIdleDelay != widget.ambientIdleDelay) {
      if ((!widget.active || !widget.enableAmbientIdle) && _ambientIdle) {
        setState(() {
          _ambientIdle = false;
          _peekReturning = false;
        });
      }
      _armIdleTimer();
    }
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _hoverPeekTimer?.cancel();
    _pointer.dispose();
    super.dispose();
  }

  void _armIdleTimer() {
    _idleTimer?.cancel();
    if (!widget.active || !widget.enableAmbientIdle || _isFlutterTest) return;
    _idleTimer = Timer(widget.ambientIdleDelay, () {
      if (mounted && widget.active && widget.enableAmbientIdle) {
        setState(() {
          _peekReturning = false;
          _ambientIdle = true;
        });
      }
    });
  }

  void _wakeAmbient() {
    if (_ambientIdle || _peekReturning) {
      setState(() {
        _ambientIdle = false;
        _peekReturning = false;
      });
    }
    _armIdleTimer();
  }

  @override
  Widget build(BuildContext context) {
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final effectiveDimmed = widget.active && _ambientIdle && !_heroHovered;
    final dimDuration = reducedMotion
        ? Duration.zero
        : (effectiveDimmed
              ? Duration(milliseconds: _peekReturning ? 850 : 2400)
              : const Duration(milliseconds: 240));
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth > 0 ? constraints.maxWidth : 1.0;
        final h = constraints.maxHeight > 0 ? constraints.maxHeight : 1.0;
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => _wakeAmbient(),
          onPointerSignal: (_) => _wakeAmbient(),
          child: MouseRegion(
            opaque: false,
            onHover: (event) {
              final nx = ((event.localPosition.dx / w) - 0.5) * 2.0;
              final ny = ((event.localPosition.dy / h) - 0.5) * 2.0;
              _pointer.value = AtmospherePointerState(
                active: true,
                localPosition: event.localPosition,
                normalized: Offset(nx.clamp(-1.0, 1.0), ny.clamp(-1.0, 1.0)),
              );
              // Dwell-debounced peek: rapid sweeps across the center never flash
              // the Hero awake; resting >= 180ms temporarily brightens it without
              // interrupting sleep.
              final insideHero = nx.abs() < 0.44 && ny.abs() < 0.36;
              if (insideHero != _insideHeroRegion) {
                _insideHeroRegion = insideHero;
                _hoverPeekTimer?.cancel();
                if (insideHero) {
                  if (!_ambientIdle) {
                    if (!_heroHovered) setState(() => _heroHovered = true);
                  } else {
                    _hoverPeekTimer = Timer(_hoverPeekDelay, () {
                      if (mounted && _insideHeroRegion && !_heroHovered) {
                        setState(() => _heroHovered = true);
                      }
                    });
                  }
                } else if (_heroHovered) {
                  setState(() {
                    if (_ambientIdle) _peekReturning = true;
                    _heroHovered = false;
                  });
                }
              }
            },
            onExit: (_) {
              _pointer.value = AtmospherePointerState.idle;
              _insideHeroRegion = false;
              _hoverPeekTimer?.cancel();
              if (_heroHovered) {
                setState(() {
                  if (_ambientIdle) _peekReturning = true;
                  _heroHovered = false;
                });
              }
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                EmptyStateAtmosphere(
                  active: widget.active,
                  remoteMode: widget.remoteMode,
                  pluginId: widget.pluginId,
                  pointer: _pointer,
                  ambientReveal: effectiveDimmed,
                ),
                if (widget.dimChild)
                  AnimatedOpacity(
                    opacity: effectiveDimmed ? 0.14 : 1.0,
                    duration: dimDuration,
                    curve: Curves.easeOutCubic,
                    child: widget.child,
                  )
                else
                  _AmbientObservatoryScope(
                    dimmed: effectiveDimmed,
                    duration: dimDuration,
                    child: widget.child,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Pluggable empty-state atmosphere host mirroring
/// `polyglot-web/src/core/ui/AerospaceAtmosphere.tsx`.
final class EmptyStateAtmosphere extends StatelessWidget {
  const EmptyStateAtmosphere({
    super.key,
    this.active = true,
    this.remoteMode = false,
    this.pluginId,
    this.pointer,
    this.ambientReveal = false,
  });

  final bool active;
  final bool remoteMode;
  final String? pluginId;
  final ValueListenable<AtmospherePointerState>? pointer;
  final bool ambientReveal;

  @override
  Widget build(BuildContext context) {
    ensureBuiltinAtmospherePluginsRegistered();
    final plugin = AtmosphereBackdropRegistry.instance.resolve(pluginId);
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    return IgnorePointer(
      child: plugin.build(
        context,
        AtmosphereRenderContext(
          active: active,
          remoteMode: remoteMode,
          reducedMotion: reducedMotion,
          pointer: pointer,
          ambientReveal: ambientReveal,
        ),
      ),
    );
  }
}

// ============================================================================
// Built-in Plugins: Kepler Orbital (default), Minimal Glow, Clean Canvas
// ============================================================================

final class _KeplerOrbitalBackdropPlugin implements AtmosphereBackdropPlugin {
  const _KeplerOrbitalBackdropPlugin();

  @override
  String get id => 'kepler-orbital';
  @override
  String get labelZh => '开普勒星轨';
  @override
  String get labelEn => 'Kepler Orbital';
  @override
  String get descriptionZh => '实时 3D 霍曼转移轨道、J2000 导航星图与像素参数遥测';
  @override
  String get descriptionEn =>
      'Live 3D Hohmann transfer orbit, J2000 star chart, and pixel telemetry';

  @override
  Widget build(BuildContext context, AtmosphereRenderContext renderContext) {
    return _KeplerOrbitalCanvasWidget(
      active: renderContext.active,
      remoteMode: renderContext.remoteMode,
      reducedMotion: renderContext.reducedMotion,
      pointer: renderContext.pointer,
      ambientReveal: renderContext.ambientReveal,
    );
  }
}

final class _MinimalHaloBackdropPlugin implements AtmosphereBackdropPlugin {
  const _MinimalHaloBackdropPlugin();

  @override
  String get id => 'minimal-halo';
  @override
  String get labelZh => '微光氛围';
  @override
  String get labelEn => 'Minimal Glow';
  @override
  String get descriptionZh => '仅保留柔和的径向光晕，纯净克制';
  @override
  String get descriptionEn => 'Soft ambient radial glow only';

  @override
  Widget build(BuildContext context, AtmosphereRenderContext renderContext) {
    final colors = context.colors;
    final isDark = context.isDark;
    final remoteAccent =
        isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);
    final primary =
        renderContext.remoteMode ? remoteAccent : colors.accentPrimary;
    final secondary =
        renderContext.remoteMode ? remoteAccent : colors.accentSecondary;

    return AnimatedOpacity(
      opacity: renderContext.active ? 1.0 : 0.0,
      duration: renderContext.reducedMotion
          ? Duration.zero
          : const Duration(milliseconds: 300),
      child: ClipRect(
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _MinimalHaloPainter(
              isDark: isDark,
              primary: primary,
              secondary: secondary,
            ),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

final class _NoneBackdropPlugin implements AtmosphereBackdropPlugin {
  const _NoneBackdropPlugin();

  @override
  String get id => 'none';
  @override
  String get labelZh => '纯净背景';
  @override
  String get labelEn => 'Clean Canvas';
  @override
  String get descriptionZh => '关闭背景视觉层，专注文字输入';
  @override
  String get descriptionEn => 'Disable backdrop layer for a clean surface';

  @override
  Widget build(BuildContext context, AtmosphereRenderContext renderContext) =>
      const SizedBox.shrink();
}

final class _MinimalHaloPainter extends CustomPainter {
  const _MinimalHaloPainter({
    required this.isDark,
    required this.primary,
    required this.secondary,
  });

  final bool isDark;
  final Color primary;
  final Color secondary;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final center = Offset(size.width * 0.5, size.height * 0.54);
    final radius = (size.width * 0.42).clamp(240.0, 540.0);
    final paint = Paint()
      ..shader = RadialGradient(
        colors: isDark
            ? [
                primary.withValues(alpha: 0.11),
                secondary.withValues(alpha: 0.038),
                Colors.transparent,
              ]
            : [
                primary.withValues(alpha: 0.055),
                secondary.withValues(alpha: 0.038),
                Colors.transparent,
              ],
        stops: const [0.0, 0.45, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawCircle(center, radius, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MinimalHaloPainter oldDelegate) =>
      oldDelegate.isDark != isDark ||
      oldDelegate.primary != primary ||
      oldDelegate.secondary != secondary;
}

// ============================================================================
// Live 3D Vector Keplerian Orbital Canvas Widget (Native HiDPI, Zero Blur)
// ============================================================================

final class _KeplerOrbitalCanvasWidget extends StatefulWidget {
  const _KeplerOrbitalCanvasWidget({
    required this.active,
    required this.remoteMode,
    required this.reducedMotion,
    required this.pointer,
    required this.ambientReveal,
  });

  final bool active;
  final bool remoteMode;
  final bool reducedMotion;
  final ValueListenable<AtmospherePointerState>? pointer;
  final bool ambientReveal;

  @override
  State<_KeplerOrbitalCanvasWidget> createState() =>
      _KeplerOrbitalCanvasWidgetState();
}

final class _KeplerOrbitalCanvasWidgetState
    extends State<_KeplerOrbitalCanvasWidget>
    with SingleTickerProviderStateMixin {
  final _KeplerSimulationState _sim = _KeplerSimulationState();
  Ticker? _ticker;
  Duration _lastElapsed = Duration.zero;

  @override
  void initState() {
    super.initState();
    _sim.wantActive = widget.active;
    _sim.assembly = (widget.reducedMotion || _isFlutterTest)
        ? (widget.active ? 1.0 : 0.0)
        : (widget.active ? 0.04 : 0.0);
    widget.pointer?.addListener(_onPointerUpdate);
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant _KeplerOrbitalCanvasWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pointer != widget.pointer) {
      oldWidget.pointer?.removeListener(_onPointerUpdate);
      widget.pointer?.addListener(_onPointerUpdate);
    }
    if (oldWidget.active != widget.active) {
      if (widget.active && !oldWidget.active) {
        _sim.lockAcquiredMs = _sim.nowMs + 180.0;
      }
      _sim.wantActive = widget.active;
      if (widget.reducedMotion || _isFlutterTest) {
        _sim.assembly = widget.active ? 1.0 : 0.0;
      }
      _syncTicker();
    } else if (oldWidget.reducedMotion != widget.reducedMotion) {
      _syncTicker();
    }
  }

  @override
  void dispose() {
    widget.pointer?.removeListener(_onPointerUpdate);
    _ticker?.dispose();
    _sim.dispose();
    super.dispose();
  }

  void _onPointerUpdate() {
    final p = widget.pointer?.value ?? AtmospherePointerState.idle;
    _sim.updatePointer(p);
  }

  void _syncTicker() {
    if (widget.reducedMotion || _isFlutterTest) {
      _ticker?.stop();
      return;
    }
    if (!_sim.wantActive && _sim.assembly <= 0.001) {
      _ticker?.stop();
      return;
    }
    _ticker ??= createTicker(_onTick);
    if (!_ticker!.isActive) {
      _lastElapsed = Duration.zero;
      _ticker!.start();
    }
  }

  void _onTick(Duration elapsed) {
    final elapsedMs = elapsed.inMilliseconds.toDouble();
    final deltaMs = _lastElapsed == Duration.zero
        ? 16.0
        : (elapsed - _lastElapsed).inMicroseconds / 1000.0;
    // Full native 60-144Hz during transitions/hover/decode; calm 30Hz cruise at idle
    if (!_sim.isHighActivity(elapsedMs) && deltaMs < 32.0) {
      return;
    }
    final dt = (deltaMs / 1000.0).clamp(0.0, 0.05);
    _lastElapsed = elapsed;
    _sim.step(dt, elapsedMs);
    if (!_sim.wantActive && _sim.assembly <= 0.001) {
      _ticker?.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final remoteAccent =
        isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);
    final primaryTone = widget.remoteMode ? remoteAccent : colors.accentPrimary;
    final orbitalTone =
        widget.remoteMode ? remoteAccent : colors.accentSecondary;

    _sim.targetReveal = widget.ambientReveal ? 1.0 : 0.0;
    if (widget.reducedMotion) {
      _sim.revealMix = _sim.targetReveal;
    }

    return ClipRect(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _KeplerOrbitalPainter(
            sim: _sim,
            isDark: isDark,
            reducedMotion: widget.reducedMotion,
            primaryTone: primaryTone,
            orbitalTone: orbitalTone,
            textPrimary: colors.textPrimary,
            textMuted: colors.textMuted,
            bgBase: colors.bgCanvas,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

final class _KeplerSimulationState extends ChangeNotifier {
  static const double _degToRad = math.pi / 180.0;
  static const List<String> _autoCycleIds = [
    'probe',
    'apoapsis',
    'l4',
    'periapsis',
    'star:polaris',
    'star:navi',
    'star:alkaid',
  ];

  bool pointerActive = false;
  Offset pointerLocal = Offset.zero;
  Offset targetNorm = Offset.zero;
  Offset norm = Offset.zero;

  double probeNuDeg = AstrodynamicsPlate.instance.spacecraft.nuDeg;
  double nowMs = 0.0;

  String lockedId = 'probe';
  double lockAcquiredMs = 0.0;
  int autoCycleIndex = 0;
  double lastAutoSwitchMs = 0.0;
  double targetReveal = 0.0;
  double revealMix = 0.0;
  bool wantActive = true;
  double assembly = 1.0;
  double lastPointerMoveMs = 0.0;

  bool isHighActivity(double elapsedMs) {
    final camDelta =
        (targetNorm.dx - norm.dx).abs() + (targetNorm.dy - norm.dy).abs();
    final revealDelta = ((wantActive ? targetReveal : 0.0) - revealMix).abs();
    return (assembly > 0.001 && assembly < 0.999) ||
        camDelta > 0.004 ||
        revealDelta > 0.005 ||
        (elapsedMs - lastPointerMoveMs) < 550.0 ||
        (elapsedMs - lockAcquiredMs) < 340.0;
  }

  void updatePointer(AtmospherePointerState state) {
    pointerActive = state.active;
    pointerLocal = state.localPosition;
    targetNorm = state.normalized;
    lastPointerMoveMs = nowMs;
  }

  void step(double dtSec, double elapsedMs) {
    nowMs = elapsedMs;
    final targetAsm = wantActive ? 1.0 : 0.0;
    final asmSpeed = wantActive ? 2.25 : 3.45;
    if (assembly < targetAsm) {
      assembly = math.min(1.0, assembly + dtSec * asmSpeed);
    } else if (assembly > targetAsm) {
      assembly = math.max(0.0, assembly - dtSec * asmSpeed);
    }

    final lerp = 1.0 - math.exp(-dtSec * 6.5);
    norm = Offset(
      norm.dx + (targetNorm.dx - norm.dx) * lerp,
      norm.dy + (targetNorm.dy - norm.dy) * lerp,
    );

    final effectiveReveal = wantActive ? targetReveal : 0.0;
    final revealRate = effectiveReveal > revealMix ? 1.45 : 7.5;
    final revealT = 1.0 - math.exp(-dtSec * revealRate);
    revealMix += (effectiveReveal - revealMix) * revealT;

    final plate = AstrodynamicsPlate.instance;
    final curR =
        plate.semiLatusRectum /
        (1.0 + plate.eccentricity * math.cos(probeNuDeg * _degToRad));
    final angularDegPerSec =
        7.2 * math.pow(plate.semiLatusRectum / curR, 2).toDouble();
    probeNuDeg = (probeNuDeg + angularDegPerSec * dtSec) % 360.0;

    if (nowMs - lastAutoSwitchMs > 5600.0) {
      autoCycleIndex = (autoCycleIndex + 1) % _autoCycleIds.length;
      lastAutoSwitchMs = nowMs;
    }

    notifyListeners();
  }

  String get currentAutoId => _autoCycleIds[autoCycleIndex];
}

final class _TelemetryTarget {
  const _TelemetryTarget({
    required this.id,
    required this.position,
    required this.title,
    required this.subtitle,
    this.isPrimary = false,
  });

  final String id;
  final Offset position;
  final String title;
  final String subtitle;
  final bool isPrimary;
}

final class _KeplerOrbitalPainter extends CustomPainter {
  _KeplerOrbitalPainter({
    required this.sim,
    required this.isDark,
    required this.reducedMotion,
    required this.primaryTone,
    required this.orbitalTone,
    required this.textPrimary,
    required this.textMuted,
    required this.bgBase,
  }) : super(repaint: sim);

  final _KeplerSimulationState sim;
  final bool isDark;
  final bool reducedMotion;
  final Color primaryTone;
  final Color orbitalTone;
  final Color textPrimary;
  final Color textMuted;
  final Color bgBase;

  static const double _degToRad = math.pi / 180.0;

  double _heroCalmWeight(Offset p, Size size) {
    final reveal = sim.revealMix;
    if (reveal >= 0.995) return 1.0;
    final cx = size.width * 0.5;
    final cy = size.height * 0.47;
    final rx = math.min(365.0, size.width * 0.34);
    final ry = math.min(205.0, size.height * 0.30);
    final nx = (p.dx - cx) / math.max(1.0, rx);
    final ny = (p.dy - cy) / math.max(1.0, ry);
    final d = math.sqrt(nx * nx + ny * ny);
    var base = 1.0;
    if (d <= 0.48) {
      base = 0.25;
    } else if (d < 1.25) {
      final t = (d - 0.48) / (1.25 - 0.48);
      base = 0.25 + 0.75 * (t * t * (3.0 - 2.0 * t));
    }
    return base + (1.0 - base) * reveal;
  }

  static double _easeOutCubic(double t) {
    final c = t.clamp(0.0, 1.0);
    return 1.0 - math.pow(1.0 - c, 3).toDouble();
  }

  static double _stageP(double p, double start, double end) {
    if (end <= start) return p >= end ? 1.0 : 0.0;
    return _easeOutCubic((p - start) / (end - start));
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final asm = sim.assembly;
    if (asm <= 0.001) return;

    final starsP = _stageP(asm, 0.0, 0.38);
    final ringsP = _stageP(asm, 0.08, 0.68);
    final conicP = _stageP(asm, 0.32, 0.86);
    final nodesP = _stageP(asm, 0.48, 0.92);
    final telemetryP = _stageP(asm, 0.64, 1.0);
    final reticleP = _stageP(asm, 0.02, 0.42);
    final assemblyScale = sim.wantActive
        ? 0.94 + 0.06 * _easeOutCubic(asm)
        : 1.0 + 0.055 * (1.0 - _easeOutCubic(asm));
    final entryTiltBoost =
        (1.0 - _easeOutCubic(asm)) * (sim.wantActive ? 14.0 : -12.0);

    final plate = AstrodynamicsPlate.instance;
    final now = sim.nowMs;
    final w = size.width;
    final h = size.height;

    final scaleFit = math.max(
      w / AstrodynamicsPlate.viewBoxWidth,
      h / AstrodynamicsPlate.viewBoxHeight,
    );
    final offsetX = (w - AstrodynamicsPlate.viewBoxWidth * scaleFit) * 0.5;
    final offsetY = (h - AstrodynamicsPlate.viewBoxHeight * scaleFit) * 0.5;

    final pitchDeg = 25.0 + sim.norm.dy * 11.5 + entryTiltBoost;
    final yawDeg = -sim.norm.dx * 14.5;
    final focusScreen = Offset(w * 0.5, h * 0.54);
    final orbitScale = math.min(w / 910.0, h / 660.0) * assemblyScale;

    final cam = OrbitalCamera(
      pitchRad: pitchDeg * _degToRad,
      yawRad: yawDeg * _degToRad,
      focalLength: 2100.0,
      origin: focusScreen,
    );

    Offset projOrb(double ox, double oy, [double oz = 0.0]) =>
        AstrodynamicsPlate.projectOrbital3D(
          x: ox * orbitScale,
          y: oy * orbitScale,
          z: oz * orbitScale,
          camera: cam,
        ).position;

    // 1. Soft ambient gravitational focus halo
    final haloRadius = (w * 0.40).clamp(240.0, 540.0);
    canvas.drawCircle(
      focusScreen,
      haloRadius,
      Paint()
        ..shader = RadialGradient(
          colors: isDark
              ? [
                  primaryTone.withValues(alpha: 0.08 * ringsP),
                  orbitalTone.withValues(alpha: 0.035 * ringsP),
                  Colors.transparent,
                ]
              : [
                  primaryTone.withValues(alpha: 0.042 * ringsP),
                  orbitalTone.withValues(alpha: 0.024 * ringsP),
                  Colors.transparent,
                ],
          stops: const [0.0, 0.45, 1.0],
        ).createShader(Rect.fromCircle(center: focusScreen, radius: haloRadius)),
    );

    final targets = <_TelemetryTarget>[];

    // 2. Plane 0: Conformal J2000 North-Polar Stereographic Starfield
    final starShift = Offset(-sim.norm.dx * 10.0, -sim.norm.dy * 7.0);
    Offset projectStar(Offset p) =>
        Offset(offsetX + p.dx * scaleFit, offsetY + p.dy * scaleFit) +
        starShift;

    if (starsP > 0.02) {
      final asterismPaint = Paint()
        ..color = textPrimary.withValues(
          alpha: (isDark ? 0.095 : 0.19) * _stageP(asm, 0.16, 0.52),
        )
        ..strokeWidth = isDark ? 0.8 : 0.95
        ..style = PaintingStyle.stroke;
      for (final seg in plate.asterisms) {
        canvas.drawLine(projectStar(seg.from), projectStar(seg.to), asterismPaint);
      }
    }

    final starBaseScale = isDark ? 1.0 : 0.92;
    final starRadiusScale = isDark ? 1.0 : 1.28;
    final lightWarmInk =
        Color.lerp(orbitalTone, textPrimary, 0.22) ?? orbitalTone;
    for (var si = 0; si < plate.stars.length; si++) {
      final s = plate.stars[si];
      final pos = projectStar(s.position);
      if (pos.dx < 8 || pos.dx > w - 8 || pos.dy < 8 || pos.dy > h - 8) {
        continue;
      }
      final staggerStart = (si / plate.stars.length) * 0.24;
      final starLocalP = _stageP(asm, staggerStart, staggerStart + 0.22);
      if (starLocalP <= 0.01) continue;

      final calm = _heroCalmWeight(pos, size);
      final twinkle = reducedMotion
          ? 1.0
          : 0.78 +
              0.22 *
                  math.sin(
                    (now / 1000.0) * ((2.0 * math.pi) / s.twinkleDur) +
                        s.twinkleDelay,
                  );
      final alpha = (s.opacity * starBaseScale * calm * twinkle * starLocalP)
          .clamp(0.0, 1.0);
      final starRadius =
          s.radius * starRadiusScale * (0.45 + 0.55 * starLocalP);
      final starColor = s.warm
          ? (isDark ? orbitalTone : lightWarmInk)
          : textPrimary;
      if (!isDark && s.mag < 1.8) {
        canvas.drawCircle(
          pos,
          starRadius * 2.25,
          Paint()..color = starColor.withValues(alpha: (alpha * 0.22).clamp(0.0, 1.0)),
        );
      }
      canvas.drawCircle(
        pos,
        starRadius,
        Paint()..color = starColor.withValues(alpha: alpha),
      );

      targets.add(
        _TelemetryTarget(
          id: 'star:${s.id}',
          position: pos,
          title: '* ${s.name} / ${s.designation}',
          subtitle:
              '${s.catalogTag} / ${s.raText} ${s.decText} / M${s.mag.toStringAsFixed(2)}',
        ),
      );
    }

    // 3. Plane 1: Counter-rotating sweep-draw 3D Keplerian orbits (1 deg steps)
    if (ringsP > 0.01) {
      final sweepDeg = math.max(2, (360.0 * ringsP).round());
      final r1Path = Path();
      final r2Path = Path();
      for (var step = 0; step <= sweepDeg; step += 1) {
        final rad1 = (plate.omegaDeg + step) * _degToRad;
        final rad2 = (plate.omegaDeg + 180.0 - step) * _degToRad;
        final p1 = projOrb(plate.r1 * math.cos(rad1), plate.r1 * math.sin(rad1));
        final p2 = projOrb(plate.r2 * math.cos(rad2), plate.r2 * math.sin(rad2));
        if (step == 0) {
          r1Path.moveTo(p1.dx, p1.dy);
          r2Path.moveTo(p2.dx, p2.dy);
        } else {
          r1Path.lineTo(p1.dx, p1.dy);
          r2Path.lineTo(p2.dx, p2.dy);
        }
      }
      if (sweepDeg >= 360) {
        r1Path.close();
        r2Path.close();
      }

      final ringAlphaScale = math.min(1.0, ringsP * 1.4);
      canvas.drawPath(
        r1Path,
        Paint()
          ..color = orbitalTone.withValues(alpha: (isDark ? 0.16 : 0.22) * ringAlphaScale)
          ..strokeWidth = 1.0
          ..style = PaintingStyle.stroke,
      );
      canvas.drawPath(
        r2Path,
        Paint()
          ..color = orbitalTone.withValues(alpha: (isDark ? 0.22 : 0.30) * ringAlphaScale)
          ..strokeWidth = 1.1
          ..style = PaintingStyle.stroke,
      );

      final ticksP = _stageP(asm, 0.18, 0.78);
      if (ticksP > 0.01) {
        for (final tick in plate.protractorTicks) {
          final angleFromStart =
              (((plate.omegaDeg + 180.0 - tick.angleDeg) % 360.0) + 360.0) % 360.0;
          if (angleFromStart > sweepDeg + 6.0) continue;
          final p0 = projOrb(
            tick.start.dx - plate.focus.dx,
            tick.start.dy - plate.focus.dy,
          );
          final p1 = projOrb(
            tick.end.dx - plate.focus.dx,
            tick.end.dy - plate.focus.dy,
          );
          final (alpha, strokeW) = switch (tick.tier) {
            ProtractorTickTier.major => (isDark ? 0.34 : 0.44, 1.15),
            ProtractorTickTier.medium => (isDark ? 0.23 : 0.32, 0.9),
            ProtractorTickTier.minor => (isDark ? 0.14 : 0.21, 0.85),
          };
          canvas.drawLine(
            p0,
            p1,
            Paint()
              ..color = orbitalTone.withValues(alpha: alpha * ticksP)
              ..strokeWidth = strokeW
              ..strokeCap = StrokeCap.round,
          );
        }
      }
    }

    // Ecliptic Polar Normal Axis (+Z stem through focus F1)
    final f1Proj = projOrb(0, 0, 0);
    if (ringsP > 0.05) {
      final zNorth = projOrb(0, 0, 48 * ringsP);
      final zSouth = projOrb(0, 0, -26 * ringsP);
      _drawDashedLine(
        canvas,
        zSouth,
        zNorth,
        Paint()
          ..color = orbitalTone.withValues(alpha: (isDark ? 0.17 : 0.24) * ringsP)
          ..strokeWidth = 0.95
          ..style = PaintingStyle.stroke,
        dash: 2.0,
        gap: 4.5,
      );
      canvas.drawCircle(
        f1Proj,
        2.0 * ringsP,
        Paint()..color = orbitalTone.withValues(alpha: (isDark ? 0.24 : 0.32) * ringsP),
      );
    }

    // Line of Apsides & CR3BP L4 equilateral legs & Hohmann conic progressive trace
    final pRel = plate.periapsis.position - plate.focus;
    final aRel = plate.apoapsis.position - plate.focus;
    final l4Rel = plate.lagrangeL4 - plate.focus;
    final peri3D = projOrb(pRel.dx, pRel.dy);
    final apo3D = projOrb(aRel.dx, aRel.dy);
    final l43D = projOrb(l4Rel.dx, l4Rel.dy);

    if (conicP > 0.01) {
      _drawDashedLine(
        canvas,
        projOrb(pRel.dx * conicP, pRel.dy * conicP),
        projOrb(aRel.dx * conicP, aRel.dy * conicP),
        Paint()
          ..color = orbitalTone.withValues(alpha: (isDark ? 0.14 : 0.20) * conicP)
          ..strokeWidth = 0.95,
        dash: 2.5,
        gap: 7.0,
      );
      final l4LegPaint = Paint()
        ..color = orbitalTone.withValues(alpha: (isDark ? 0.17 : 0.25) * conicP)
        ..strokeWidth = 0.95;
      _drawDashedLine(
        canvas,
        f1Proj,
        projOrb(l4Rel.dx * conicP, l4Rel.dy * conicP),
        l4LegPaint,
        dash: 3.0,
        gap: 6.5,
      );
      _drawDashedLine(
        canvas,
        apo3D,
        projOrb(
          aRel.dx + (l4Rel.dx - aRel.dx) * conicP,
          aRel.dy + (l4Rel.dy - aRel.dy) * conicP,
        ),
        l4LegPaint,
        dash: 3.0,
        gap: 6.5,
      );

      final transferCount =
          math.max(2, (plate.transferArcPoints.length * conicP).round());
      final returnCount =
          math.max(2, (plate.returnArcPoints.length * conicP).round());
      final transfer3D = <Offset>[
        for (var i = 0; i < transferCount; i++)
          projOrb(
            plate.transferArcPoints[i].dx - plate.focus.dx,
            plate.transferArcPoints[i].dy - plate.focus.dy,
          ),
      ];
      final return3D = <Offset>[
        for (var i = 0; i < returnCount; i++)
          projOrb(
            plate.returnArcPoints[i].dx - plate.focus.dx,
            plate.returnArcPoints[i].dy - plate.focus.dy,
          ),
      ];

      _drawDashedPolyline(
        canvas,
        return3D,
        Paint()
          ..color = orbitalTone.withValues(alpha: (isDark ? 0.16 : 0.23) * conicP)
          ..strokeWidth = 1.0
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke,
        dash: 2.0,
        gap: 7.5,
      );
      _drawDashedPolyline(
        canvas,
        transfer3D,
        Paint()
          ..color = orbitalTone.withValues(alpha: (isDark ? 0.42 : 0.54) * conicP)
          ..strokeWidth = 1.35
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke,
        dash: 5.0,
        gap: 6.0,
        phase: reducedMotion ? 0.0 : ((now / 1000.0) * 6.0) % 11.0,
      );
    }

    // Smooth radial Hero calm-scrim — scales with assembly & dissolves in idle observatory mode
    final scrimMult = ((1.0 - sim.revealMix) * ringsP).clamp(0.0, 1.0);
    if (scrimMult > 0.01) {
      final scrimCenter = Offset(w * 0.5, h * 0.46);
      final scrimRadius = (w * 0.34).clamp(240.0, 390.0);
      canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..shader = RadialGradient(
            colors: [
              bgBase.withValues(alpha: (isDark ? 0.68 : 0.62) * scrimMult),
              bgBase.withValues(alpha: (isDark ? 0.34 : 0.28) * scrimMult),
              bgBase.withValues(alpha: 0.0),
            ],
            stops: const [0.05, 0.58, 1.0],
          ).createShader(Rect.fromCircle(center: scrimCenter, radius: scrimRadius)),
      );
    }

    // Crisp L4 diamond above scrim
    if (nodesP > 0.02) {
      final dSize = 4.5 * nodesP;
      final diamond = Path()
        ..moveTo(l43D.dx, l43D.dy - dSize)
        ..lineTo(l43D.dx + dSize, l43D.dy)
        ..lineTo(l43D.dx, l43D.dy + dSize)
        ..lineTo(l43D.dx - dSize, l43D.dy)
        ..close();
      canvas.drawPath(diamond, Paint()..color = bgBase);
      canvas.drawPath(
        diamond,
        Paint()
          ..color = orbitalTone.withValues(alpha: (isDark ? 0.68 : 0.80) * nodesP)
          ..strokeWidth = 1.15
          ..style = PaintingStyle.stroke,
      );
    }
    targets.add(
      _TelemetryTarget(
        id: 'l4',
        position: l43D,
        title: 'CR3BP L4 / TROJAN',
        subtitle: 'ANG +60.0 DEG / EQUILATERAL / 1.524 AU',
      ),
    );

    // Periapsis P & Apoapsis A nodes
    if (nodesP > 0.02) {
      _drawApsisNode(
        canvas,
        peri3D,
        projOrb(
          pRel.dx + plate.periapsis.tangent.dx * 16.0 * nodesP,
          pRel.dy + plate.periapsis.tangent.dy * 16.0 * nodesP,
        ),
        3.2 * nodesP,
        nodesP,
      );
      _drawApsisNode(
        canvas,
        apo3D,
        projOrb(
          aRel.dx + plate.apoapsis.tangent.dx * 16.0 * nodesP,
          aRel.dy + plate.apoapsis.tangent.dy * 16.0 * nodesP,
        ),
        3.6 * nodesP,
        nodesP,
      );
    }
    targets.addAll([
      _TelemetryTarget(
        id: 'periapsis',
        position: peri3D,
        title: 'PERIAPSIS / DV1 BURN',
        subtitle: 'R1=1.000 AU / V=32.73 KM/S / +2.94',
      ),
      _TelemetryTarget(
        id: 'apoapsis',
        position: apo3D,
        title: 'APOAPSIS / DV2 INSERT',
        subtitle: 'R2=1.524 AU / V=21.48 KM/S / +2.65',
      ),
    ]);

    // 4. Interactive Pointer Azimuthal Vernier on Outer Orbit r2
    double? liveBearingDeg;
    if (sim.pointerActive && sim.wantActive && telemetryP > 0.1) {
      final hit = AstrodynamicsPlate.unprojectPointerToOrbitalPlane(
        screenPoint: sim.pointerLocal,
        camera: cam,
      );
      if (hit != null) {
        liveBearingDeg = hit.azimuthDeg;
        final cos = math.cos(hit.azimuthRad);
        final sin = math.sin(hit.azimuthRad);
        final innerTick = projOrb((plate.r2 - 7) * cos, (plate.r2 - 7) * sin);
        final outerTick = projOrb((plate.r2 + 13) * cos, (plate.r2 + 13) * sin);
        final ringPt = projOrb(plate.r2 * cos, plate.r2 * sin);

        _drawDashedLine(
          canvas,
          f1Proj,
          ringPt,
          Paint()
            ..color = primaryTone.withValues(alpha: isDark ? 0.16 : 0.22)
            ..strokeWidth = 0.9,
          dash: 2.5,
          gap: 6.0,
        );
        canvas.drawLine(
          innerTick,
          outerTick,
          Paint()
            ..color = primaryTone.withValues(alpha: isDark ? 0.76 : 0.86)
            ..strokeWidth = 1.4
            ..strokeCap = StrokeCap.round,
        );
        canvas.drawCircle(
          ringPt,
          2.2,
          Paint()..color = primaryTone.withValues(alpha: 0.9),
        );
        _paintMonoText(
          canvas,
          'AZ ${hit.azimuthDeg.toStringAsFixed(1).padLeft(5, '0')}',
          Offset(
            ringPt.dx > w * 0.74 ? outerTick.dx - 6 : outerTick.dx + 6,
            outerTick.dy - 5,
          ),
          primaryTone.withValues(alpha: isDark ? 0.62 : 0.74),
          fontSize: 8.0,
          alignRight: ringPt.dx > w * 0.74,
        );
      }
    }

    // 5. Live Keplerian Spacecraft Probe + Dynamic Vis-Viva Velocity Vector
    final craft = AstrodynamicsPlate.evaluateKeplerPoint(
      focus: plate.focus,
      semiLatusRectum: plate.semiLatusRectum,
      eccentricity: plate.eccentricity,
      omegaDeg: plate.omegaDeg,
      nuDeg: sim.probeNuDeg,
    );
    final cRel = craft.position - plate.focus;
    final craft3D = projOrb(cRel.dx, cRel.dy);
    final speedNorm = (craft.speedKmS - 20.0) / 14.0;
    final velVecLen = 18.0 + speedNorm * 16.0;
    final velTip3D = projOrb(
      cRel.dx + craft.tangent.dx * velVecLen,
      cRel.dy + craft.tangent.dy * velVecLen,
    );

    final sDelta = velTip3D - craft3D;
    final slen = sDelta.distance == 0 ? 1.0 : sDelta.distance;
    final st = sDelta / slen;
    final sn = Offset(-st.dy, st.dx);

    final velPaint = Paint()
      ..color = primaryTone.withValues(alpha: 0.84 * nodesP)
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    if (nodesP > 0.02) {
      canvas.drawLine(craft3D, velTip3D, velPaint);
      canvas.drawPath(
        Path()
          ..moveTo(
            (velTip3D - st * 5.2 + sn * 2.6).dx,
            (velTip3D - st * 5.2 + sn * 2.6).dy,
          )
          ..lineTo(velTip3D.dx, velTip3D.dy)
          ..lineTo(
            (velTip3D - st * 5.2 - sn * 2.6).dx,
            (velTip3D - st * 5.2 - sn * 2.6).dy,
          ),
        velPaint,
      );

      final pingPhase = reducedMotion ? 0.25 : ((now / 1000.0) % 3.2) / 3.2;
      canvas.drawCircle(
        craft3D,
        4.0 + pingPhase * 15.0,
        Paint()
          ..color = primaryTone.withValues(
            alpha: (1.0 - pingPhase) * (isDark ? 0.45 : 0.52) * nodesP,
          )
          ..strokeWidth = 1.0
          ..style = PaintingStyle.stroke,
      );
      canvas.drawCircle(
        craft3D,
        7.0 * nodesP,
        Paint()..color = primaryTone.withValues(alpha: (isDark ? 0.20 : 0.22) * nodesP),
      );
      canvas.drawCircle(
        craft3D,
        2.8 * nodesP,
        Paint()..color = primaryTone.withValues(alpha: 0.96 * nodesP),
      );
    }

    targets.add(
      _TelemetryTarget(
        id: 'probe',
        position: craft3D,
        title:
            'KEPLER PROBE / NU ${craft.nuDeg.toStringAsFixed(1).padLeft(5, '0')} DEG',
        subtitle:
            'V=${craft.speedKmS.toStringAsFixed(2)} KM/S / R=${craft.rAu.toStringAsFixed(3)} AU',
        isPrimary: true,
      ),
    );

    // 6. Target Lock-On & Flickering Pixel-Mono Telemetry
    _TelemetryTarget? hovered;
    if (sim.pointerActive) {
      var bestDist = 78.0;
      for (final t in targets) {
        final maxRange = _heroCalmWeight(t.position, size) < 0.45 ? 42.0 : 78.0;
        final d = (t.position - sim.pointerLocal).distance;
        if (d < maxRange && d < bestDist) {
          bestDist = d;
          hovered = t;
        }
      }
    }

    _TelemetryTarget? activeTarget = hovered;
    if (activeTarget == null) {
      final desired = sim.currentAutoId;
      for (final t in targets) {
        if (t.id == desired &&
            t.position.dx > 36 &&
            t.position.dx < w - 36 &&
            t.position.dy > 30 &&
            t.position.dy < h - 30) {
          activeTarget = t;
          break;
        }
      }
      activeTarget ??= targets.last;
    }

    if (telemetryP > 0.02) {
      if (activeTarget.id != sim.lockedId) {
        sim.lockedId = activeTarget.id;
        sim.lockAcquiredMs = now;
      }
      _drawReticleAndTelemetry(
        canvas,
        size,
        activeTarget,
        now,
        isUserHovered: hovered != null,
        telemetryAlpha: telemetryP,
      );
    }

    // 7. Plane 2: Viewport-anchored Apollo Réseau corner crosses snap inward on assembly
    if (reticleP > 0.01) {
      final crossPaint = Paint()
        ..color = textMuted.withValues(alpha: (isDark ? 0.28 : 0.38) * reticleP)
        ..strokeWidth = 1.0
        ..style = PaintingStyle.stroke;
      const marginX = 24.0;
      const marginY = 22.0;
      final drift = (1.0 - reticleP) * 10.0;
      final corners = [
        Offset(marginX - drift, marginY - drift),
        Offset(w - marginX + drift, marginY - drift),
        Offset(marginX - drift, h - marginY + drift),
        Offset(w - marginX + drift, h - marginY + drift),
      ];
      for (final c in corners) {
        final sx = c.dx.roundToDouble() + 0.5;
        final sy = c.dy.roundToDouble() + 0.5;
        canvas.drawLine(Offset(sx - 5, sy), Offset(sx - 2, sy), crossPaint);
        canvas.drawLine(Offset(sx + 2, sy), Offset(sx + 5, sy), crossPaint);
        canvas.drawLine(Offset(sx, sy - 5), Offset(sx, sy - 2), crossPaint);
        canvas.drawLine(Offset(sx, sy + 2), Offset(sx, sy + 5), crossPaint);
      }

      if (telemetryP > 0.02 && w >= 680) {
        final bearingSeg = liveBearingDeg != null
            ? 'AZ ${liveBearingDeg.toStringAsFixed(1).padLeft(5, '0')} / '
            : '';
        _paintMonoText(
          canvas,
          '${bearingSeg}INC ${pitchDeg.toStringAsFixed(1)} / E=0.208 / R2:R1=1.524 / J2000',
          Offset(w - marginX, h - 16),
          textMuted.withValues(alpha: (isDark ? 0.38 : 0.50) * telemetryP),
          fontSize: 8.0,
          alignRight: true,
        );
      }
    }
  }

  void _drawReticleAndTelemetry(
    Canvas canvas,
    Size size,
    _TelemetryTarget target,
    double now, {
    required bool isUserHovered,
    required double telemetryAlpha,
  }) {
    final elapsed = now - sim.lockAcquiredMs;
    final decodeProgress = reducedMotion ? 1.0 : (elapsed / 280.0).clamp(0.0, 1.0);
    final frameSeed = (now / 36.0).floor();

    final flickerWave = reducedMotion
        ? 1.0
        : 0.90 +
            0.10 *
                (0.62 * math.sin(now * 0.0085) +
                    0.38 * math.sin(now * 0.031 + 1.4));
    final baseAlpha = (isDark ? 0.72 : 0.82) * flickerWave * telemetryAlpha;
    final accentColor = target.isPrimary ? primaryTone : orbitalTone;

    final b = isUserHovered ? 9.0 : 7.5;
    const leg = 3.5;
    final bx = target.position.dx.roundToDouble() + 0.5;
    final by = target.position.dy.roundToDouble() + 0.5;

    final bracketPaint = Paint()
      ..color = accentColor.withValues(
        alpha: (baseAlpha * (isUserHovered ? 1.15 : 0.88)).clamp(0.0, 0.92),
      )
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    final brackets = Path()
      ..moveTo(bx - b, by - b + leg)
      ..lineTo(bx - b, by - b)
      ..lineTo(bx - b + leg, by - b)
      ..moveTo(bx + b - leg, by - b)
      ..lineTo(bx + b, by - b)
      ..lineTo(bx + b, by - b + leg)
      ..moveTo(bx - b, by + b - leg)
      ..lineTo(bx - b, by + b)
      ..lineTo(bx - b + leg, by + b)
      ..moveTo(bx + b - leg, by + b)
      ..lineTo(bx + b, by + b)
      ..lineTo(bx + b, by + b - leg);
    canvas.drawPath(brackets, bracketPaint);

    // Point callout OUTWARD away from center Hero
    const marginGuard = 220.0;
    final isRightSide = target.position.dx >= size.width * 0.5;
    final placeLeft = isRightSide
        ? target.position.dx > size.width - marginGuard
        : target.position.dx > marginGuard;
    final placeBelow = target.position.dy < 86.0;
    final dirX = placeLeft ? -1.0 : 1.0;
    final dirY = placeBelow ? 1.0 : -1.0;

    final elbowX = (bx + dirX * 20.0).roundToDouble() + 0.5;
    final elbowY = (by + dirY * 14.0).roundToDouble() + 0.5;
    final railEndX = (elbowX + dirX * 16.0).roundToDouble() + 0.5;

    canvas.drawPath(
      Path()
        ..moveTo(bx + dirX * (b + 2.0), by + dirY * 3.0)
        ..lineTo(elbowX, elbowY)
        ..lineTo(railEndX, elbowY),
      Paint()
        ..color = accentColor.withValues(alpha: (baseAlpha * 0.66).clamp(0.0, 1.0))
        ..strokeWidth = 1.0
        ..style = PaintingStyle.stroke,
    );

    final decodedTitle =
        AstrodynamicsPlate.decodeTelemetryText(target.title, decodeProgress, frameSeed);
    final decodedSub = AstrodynamicsPlate.decodeTelemetryText(
      target.subtitle,
      ((decodeProgress - 0.14) / 0.86).clamp(0.0, 1.0),
      frameSeed + 19,
    );
    final cursorOn = !reducedMotion && ((now / 460.0).floor() % 2 == 0);

    const cursorW = 5.0;
    const cursorH = 7.0;
    const cursorGap = 4.0;
    final textAnchorX = railEndX + dirX * 6.0;
    final titleAnchorX =
        placeLeft ? textAnchorX - (cursorW + cursorGap) : textAnchorX;
    final titleColor =
        accentColor.withValues(alpha: (baseAlpha * 1.12).clamp(0.0, 0.94));
    final titleWidth = _paintMonoText(
      canvas,
      decodedTitle,
      Offset(titleAnchorX, elbowY - 12.0),
      titleColor,
      fontSize: 8.5,
      fontWeight: FontWeight.w600,
      alignRight: placeLeft,
    );
    if (cursorOn) {
      final cursorX = placeLeft
          ? (textAnchorX - cursorW).roundToDouble()
          : (titleAnchorX + titleWidth + cursorGap).roundToDouble();
      canvas.drawRect(
        Rect.fromLTWH(cursorX, (elbowY - 10.5).roundToDouble(), cursorW, cursorH),
        Paint()..color = titleColor,
      );
    }
    _paintMonoText(
      canvas,
      decodedSub,
      Offset(textAnchorX, elbowY),
      textPrimary.withValues(
        alpha: (baseAlpha * (isDark ? 0.66 : 0.76)).clamp(0.0, 1.0),
      ),
      fontSize: 7.5,
      alignRight: placeLeft,
    );
  }

  void _drawApsisNode(
    Canvas canvas,
    Offset center,
    Offset tip,
    double radius,
    double alphaScale,
  ) {
    final color = orbitalTone.withValues(
      alpha: (isDark ? 0.70 : 0.82) * alphaScale,
    );
    canvas.drawLine(
      center,
      tip,
      Paint()
        ..color = color
        ..strokeWidth = 1.15
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(center, radius, Paint()..color = bgBase);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = color
        ..strokeWidth = 1.15
        ..style = PaintingStyle.stroke,
    );
  }

  void _drawDashedLine(
    Canvas canvas,
    Offset start,
    Offset end,
    Paint paint, {
    required double dash,
    required double gap,
  }) {
    final total = (end - start).distance;
    if (total <= 0) return;
    final dir = (end - start) / total;
    var dist = 0.0;
    while (dist < total) {
      final next = math.min(dist + dash, total);
      canvas.drawLine(start + dir * dist, start + dir * next, paint);
      dist += dash + gap;
    }
  }

  /// O(N) arc-length dash walk over dense projected points (avoids heavy Skia
  /// `Path.computeMetrics()` + `extractPath()` allocations every frame).
  void _drawDashedPolyline(
    Canvas canvas,
    List<Offset> points,
    Paint paint, {
    required double dash,
    required double gap,
    double phase = 0.0,
  }) {
    if (points.length < 2) return;
    final period = dash + gap;
    if (period <= 0) return;

    var cursor = phase % period;
    final path = Path();
    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i];
      final b = points[i + 1];
      final dx = b.dx - a.dx;
      final dy = b.dy - a.dy;
      final segLen = math.sqrt(dx * dx + dy * dy);
      if (segLen <= 1e-4) continue;

      var pos = 0.0;
      while (pos < segLen) {
        final inDash = cursor < dash;
        final remainInState = inDash ? (dash - cursor) : (period - cursor);
        final step = math.min(remainInState, segLen - pos);
        if (inDash) {
          final t0 = pos / segLen;
          final t1 = (pos + step) / segLen;
          path.moveTo(a.dx + dx * t0, a.dy + dy * t0);
          path.lineTo(a.dx + dx * t1, a.dy + dy * t1);
        }
        pos += step;
        cursor = (cursor + step) % period;
      }
    }
    canvas.drawPath(path, paint);
  }

  double _paintMonoText(
    Canvas canvas,
    String text,
    Offset anchor,
    Color color, {
    required double fontSize,
    FontWeight fontWeight = FontWeight.w500,
    bool alignRight = false,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: PolyglotTypography.monoFamily,
          fontSize: fontSize,
          fontWeight: fontWeight,
          letterSpacing: 0.75,
          fontFeatures: const [FontFeature.tabularFigures()],
          color: color,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final x = alignRight ? anchor.dx - tp.width : anchor.dx;
    tp.paint(canvas, Offset(x.roundToDouble(), anchor.dy.roundToDouble()));
    return tp.width;
  }

  @override
  bool shouldRepaint(_KeplerOrbitalPainter oldDelegate) =>
      oldDelegate.isDark != isDark ||
      oldDelegate.reducedMotion != reducedMotion ||
      oldDelegate.primaryTone != primaryTone ||
      oldDelegate.orbitalTone != orbitalTone ||
      oldDelegate.textPrimary != textPrimary ||
      oldDelegate.textMuted != textMuted ||
      oldDelegate.bgBase != bgBase;
}
