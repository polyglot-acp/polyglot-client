import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'astrodynamics_plate.dart';
import 'atmosphere_registry.dart';
import 'glow_layer.dart';
import 'polyglot_theme.dart';

final bool _isFlutterTest =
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
    this.pluginOptions = const <String, String>{},
    this.enableAmbientIdle = true,
    this.ambientIdleDelay = const Duration(seconds: 90),
    this.dimChild = true,
  });

  final Widget child;
  final bool active;
  final bool remoteMode;
  final String? pluginId;
  final Map<String, String> pluginOptions;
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

  bool get _needsPointerTracking =>
      widget.active &&
      widget.pluginId != 'none' &&
      widget.pluginId != 'minimal-halo';

  @override
  void initState() {
    super.initState();
    _armIdleTimer();
  }

  @override
  void didUpdateWidget(covariant AstrodynamicsBackdropStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active ||
        oldWidget.pluginId != widget.pluginId ||
        oldWidget.enableAmbientIdle != widget.enableAmbientIdle ||
        oldWidget.ambientIdleDelay != widget.ambientIdleDelay) {
      if (!_needsPointerTracking) {
        _hoverPeekTimer?.cancel();
        _insideHeroRegion = false;
        _pointer.value = AtmospherePointerState.idle;
      }
      if ((!_needsPointerTracking || !widget.enableAmbientIdle) &&
          (_ambientIdle || _heroHovered || _peekReturning)) {
        setState(() {
          _ambientIdle = false;
          _heroHovered = false;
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
    if (!_needsPointerTracking || !widget.enableAmbientIdle || _isFlutterTest) {
      return;
    }
    _idleTimer = Timer(widget.ambientIdleDelay, () {
      if (mounted && _needsPointerTracking && widget.enableAmbientIdle) {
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
    final needsPointer = _needsPointerTracking;
    final effectiveDimmed = needsPointer && _ambientIdle && !_heroHovered;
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
          onPointerDown: needsPointer ? (_) => _wakeAmbient() : null,
          onPointerSignal: needsPointer ? (_) => _wakeAmbient() : null,
          child: MouseRegion(
            opaque: false,
            onHover: needsPointer
                ? (event) {
                    final nx = ((event.localPosition.dx / w) - 0.5) * 2.0;
                    final ny = ((event.localPosition.dy / h) - 0.5) * 2.0;
                    _pointer.value = AtmospherePointerState(
                      active: true,
                      localPosition: event.localPosition,
                      normalized: Offset(
                        nx.clamp(-1.0, 1.0),
                        ny.clamp(-1.0, 1.0),
                      ),
                    );
                    // Dwell-debounced peek: rapid sweeps across the center never
                    // flash the Hero awake; resting >= 180ms temporarily brightens
                    // it without interrupting sleep.
                    final insideHero = nx.abs() < 0.44 && ny.abs() < 0.36;
                    if (insideHero != _insideHeroRegion) {
                      _insideHeroRegion = insideHero;
                      _hoverPeekTimer?.cancel();
                      if (insideHero) {
                        if (!_ambientIdle) {
                          if (!_heroHovered) {
                            setState(() => _heroHovered = true);
                          }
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
                  }
                : null,
            onExit: needsPointer
                ? (_) {
                    _pointer.value = AtmospherePointerState.idle;
                    _insideHeroRegion = false;
                    _hoverPeekTimer?.cancel();
                    if (_heroHovered) {
                      setState(() {
                        if (_ambientIdle) _peekReturning = true;
                        _heroHovered = false;
                      });
                    }
                  }
                : null,
            child: Stack(
              fit: StackFit.expand,
              children: [
                EmptyStateAtmosphere(
                  active: widget.active,
                  remoteMode: widget.remoteMode,
                  pluginId: widget.pluginId,
                  pluginOptions: widget.pluginOptions,
                  pointer: _pointer,
                  ambientReveal: effectiveDimmed,
                ),
                if (widget.dimChild)
                  RepaintBoundary(
                    child: AnimatedOpacity(
                      opacity: effectiveDimmed ? 0.14 : 1.0,
                      duration: dimDuration,
                      curve: Curves.easeOutCubic,
                      child: widget.child,
                    ),
                  )
                else
                  RepaintBoundary(
                    child: _AmbientObservatoryScope(
                      dimmed: effectiveDimmed,
                      duration: dimDuration,
                      child: widget.child,
                    ),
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
    this.pluginOptions = const <String, String>{},
    this.pointer,
    this.ambientReveal = false,
  });

  final bool active;
  final bool remoteMode;
  final String? pluginId;
  final Map<String, String> pluginOptions;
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
          options: pluginOptions,
        ),
      ),
    );
  }
}

// ============================================================================
// Built-in Plugins: Kepler Orbital (default), Minimal Glow, Clean Canvas
// ============================================================================

const List<AtmospherePluginOption> _keplerOrbitalOptions = [
  AtmospherePluginOption(
    key: 'system',
    labelZh: '轨道主题',
    labelEn: 'Orbital System',
    defaultValue: 'earth-mars',
    choices: [
      AtmospherePluginOptionChoice(
        value: 'earth-mars',
        labelZh: '地火霍曼转移',
        labelEn: 'Earth -> Mars',
      ),
      AtmospherePluginOptionChoice(
        value: 'cislunar',
        labelZh: '地月阿波罗 / 阿尔忒弥斯',
        labelEn: 'Earth -> Moon',
      ),
    ],
  ),
  AtmospherePluginOption(
    key: 'complexity',
    labelZh: '星图复杂度',
    labelEn: 'Plate Density',
    defaultValue: 'standard',
    choices: [
      AtmospherePluginOptionChoice(
        value: 'standard',
        labelZh: '精简底片',
        labelEn: 'Standard',
      ),
      AtmospherePluginOptionChoice(
        value: 'rich',
        labelZh: '全量星历',
        labelEn: 'Full Observatory',
      ),
    ],
  ),
  AtmospherePluginOption(
    key: 'frameRate',
    labelZh: '交互帧率上限',
    labelEn: 'Interactive FPS Cap',
    defaultValue: '120',
    choices: [
      AtmospherePluginOptionChoice(
        value: '60',
        labelZh: '60 Hz',
        labelEn: '60 Hz',
      ),
      AtmospherePluginOptionChoice(
        value: '120',
        labelZh: '120 Hz',
        labelEn: '120 Hz',
      ),
      AtmospherePluginOptionChoice(
        value: 'native',
        labelZh: '原生刷新率',
        labelEn: 'Native',
      ),
    ],
  ),
];

final class _KeplerOrbitalBackdropPlugin extends AtmosphereBackdropPlugin {
  const _KeplerOrbitalBackdropPlugin();

  @override
  String get id => 'kepler-orbital';
  @override
  String get labelZh => '开普勒星轨';
  @override
  String get labelEn => 'Kepler Orbital';
  @override
  String get descriptionZh => '实时 3D 地火 / 地月轨道力学、J2000 星图与像素遥测';
  @override
  String get descriptionEn =>
      'Live 3D Earth-Mars & Cislunar mechanics, J2000 star chart, and telemetry';
  @override
  List<AtmospherePluginOption> get options => _keplerOrbitalOptions;

  @override
  Widget build(BuildContext context, AtmosphereRenderContext renderContext) {
    final system = renderContext.options['system'] == 'cislunar'
        ? OrbitalSystemId.cislunar
        : OrbitalSystemId.earthMars;
    final complexity = renderContext.options['complexity'] == 'rich'
        ? OrbitalComplexity.rich
        : OrbitalComplexity.standard;
    final maxInteractiveFps = switch (renderContext.options['frameRate']) {
      '60' => 60,
      'native' => null,
      _ => 120,
    };
    return _KeplerOrbitalCanvasWidget(
      active: renderContext.active,
      remoteMode: renderContext.remoteMode,
      reducedMotion: renderContext.reducedMotion,
      pointer: renderContext.pointer,
      ambientReveal: renderContext.ambientReveal,
      system: system,
      complexity: complexity,
      maxInteractiveFps: maxInteractiveFps,
    );
  }
}

final class _MinimalHaloBackdropPlugin extends AtmosphereBackdropPlugin {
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

final class _NoneBackdropPlugin extends AtmosphereBackdropPlugin {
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
    required this.system,
    required this.complexity,
    this.maxInteractiveFps = 120,
  });

  final bool active;
  final bool remoteMode;
  final bool reducedMotion;
  final ValueListenable<AtmospherePointerState>? pointer;
  final bool ambientReveal;
  final OrbitalSystemId system;
  final OrbitalComplexity complexity;
  final int? maxInteractiveFps;

  @override
  State<_KeplerOrbitalCanvasWidget> createState() =>
      _KeplerOrbitalCanvasWidgetState();
}

final class _KeplerOrbitalCanvasWidgetState
    extends State<_KeplerOrbitalCanvasWidget>
    with SingleTickerProviderStateMixin {
  final _KeplerSimulationState _sim = _KeplerSimulationState();
  final Stopwatch _clock = Stopwatch();
  Ticker? _ticker;
  Timer? _interactiveTimer;
  Timer? _cruiseTimer;
  int? _interactiveTimerPeriodMs;
  double? _lastStepMs;
  bool _windowFocused = true;

  @override
  void initState() {
    super.initState();
    _sim.wantActive = widget.active;
    _sim.system = widget.system;
    _sim.targetRich = widget.complexity == OrbitalComplexity.rich ? 1.0 : 0.0;
    _sim.richMix = _sim.targetRich;
    _sim.targetReveal = widget.ambientReveal ? 1.0 : 0.0;
    _sim.assembly = (widget.reducedMotion || _isFlutterTest)
        ? (widget.active ? 1.0 : 0.0)
        : (widget.active ? 0.04 : 0.0);
    widget.pointer?.addListener(_onPointerUpdate);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _windowFocused = PolyglotWindowScope.isFocusedOf(context);
    _syncScheduler();
  }

  @override
  void didUpdateWidget(covariant _KeplerOrbitalCanvasWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    var needsResync = false;
    if (oldWidget.pointer != widget.pointer) {
      oldWidget.pointer?.removeListener(_onPointerUpdate);
      widget.pointer?.addListener(_onPointerUpdate);
    }
    if (oldWidget.system != widget.system) {
      _sim.system = widget.system;
      _sim.autoCycleIndex = 0;
      _sim.lockedId = 'probe';
      _sim.lockAcquiredMs = (_clock.elapsedMicroseconds / 1000.0) + 120.0;
      if (!widget.reducedMotion && !_isFlutterTest && widget.active) {
        _sim.assembly = math.min(_sim.assembly, 0.14);
      }
      _sim.triggerRepaint();
      needsResync = true;
    }
    if (oldWidget.complexity != widget.complexity) {
      _sim.targetRich = widget.complexity == OrbitalComplexity.rich ? 1.0 : 0.0;
      if (widget.reducedMotion || _isFlutterTest) {
        _sim.richMix = _sim.targetRich;
      }
      _sim.triggerRepaint();
      needsResync = true;
    }
    if (oldWidget.ambientReveal != widget.ambientReveal) {
      _sim.targetReveal = widget.ambientReveal ? 1.0 : 0.0;
      needsResync = true;
    }
    if (oldWidget.active != widget.active) {
      if (widget.active && !oldWidget.active) {
        _sim.lockAcquiredMs = (_clock.elapsedMicroseconds / 1000.0) + 180.0;
      }
      _sim.wantActive = widget.active;
      if (widget.reducedMotion || _isFlutterTest) {
        _sim.assembly = widget.active ? 1.0 : 0.0;
      }
      needsResync = true;
    } else if (oldWidget.reducedMotion != widget.reducedMotion ||
        oldWidget.maxInteractiveFps != widget.maxInteractiveFps) {
      needsResync = true;
    }
    if (needsResync) {
      _syncScheduler();
    }
  }

  @override
  void dispose() {
    widget.pointer?.removeListener(_onPointerUpdate);
    _interactiveTimer?.cancel();
    _interactiveTimer = null;
    _cruiseTimer?.cancel();
    _cruiseTimer = null;
    _ticker?.dispose();
    _clock.stop();
    _sim.dispose();
    super.dispose();
  }

  void _onPointerUpdate() {
    final p = widget.pointer?.value ?? AtmospherePointerState.idle;
    final nowMs = _clock.elapsedMicroseconds / 1000.0;
    _sim.updatePointer(p, nowMs: nowMs);
    _syncScheduler();
  }

  void _stopAllScheduling() {
    _ticker?.stop();
    _interactiveTimer?.cancel();
    _interactiveTimer = null;
    _interactiveTimerPeriodMs = null;
    _cruiseTimer?.cancel();
    _cruiseTimer = null;
    _clock.stop();
    _lastStepMs = null;
    if (!_sim.wantActive && _sim.assembly <= 0.001) {
      _sim.releaseBakedPlates();
    }
  }

  void _syncScheduler() {
    if (widget.reducedMotion || _isFlutterTest || !_windowFocused) {
      _stopAllScheduling();
      return;
    }
    if (!_sim.wantActive && _sim.assembly <= 0.001) {
      _stopAllScheduling();
      return;
    }
    if (!_clock.isRunning) {
      _clock.start();
    }
    final nowMs = _clock.elapsedMicroseconds / 1000.0;
    if (_sim.isHighActivity(nowMs)) {
      _cruiseTimer?.cancel();
      _cruiseTimer = null;
      final cap = widget.maxInteractiveFps;
      if (cap != null && cap > 0) {
        // Use a dedicated paced timer when capped (60Hz / 120Hz) so Flutter's
        // VSyncWaiter does not wake up at 240Hz on high-refresh monitors.
        _ticker?.stop();
        final periodMs = math.max(8, (1000 / cap).round());
        if (_interactiveTimer == null || _interactiveTimerPeriodMs != periodMs) {
          _interactiveTimer?.cancel();
          _interactiveTimerPeriodMs = periodMs;
          _lastStepMs = nowMs;
          _interactiveTimer = Timer.periodic(
            Duration(milliseconds: periodMs),
            (_) => _onPacedTick(fallbackMs: periodMs.toDouble()),
          );
        }
      } else {
        _interactiveTimer?.cancel();
        _interactiveTimer = null;
        _interactiveTimerPeriodMs = null;
        _ticker ??= createTicker(_onTickerTick);
        if (!_ticker!.isActive) {
          _lastStepMs = nowMs;
          _ticker!.start();
        }
      }
    } else {
      _ticker?.stop();
      _interactiveTimer?.cancel();
      _interactiveTimer = null;
      _interactiveTimerPeriodMs = null;
      _cruiseTimer ??= Timer.periodic(
        const Duration(milliseconds: 33),
        (_) => _onPacedTick(fallbackMs: 33.0),
      );
    }
  }

  void _onTickerTick(Duration _) {
    _onPacedTick(fallbackMs: 16.0);
  }

  void _onPacedTick({required double fallbackMs}) {
    if (!mounted ||
        !_windowFocused ||
        widget.reducedMotion ||
        _isFlutterTest) {
      _stopAllScheduling();
      return;
    }
    final nowMs = _clock.elapsedMicroseconds / 1000.0;
    final prevMs = _lastStepMs;
    final deltaMs = prevMs == null ? fallbackMs : (nowMs - prevMs);
    final dt = (deltaMs / 1000.0).clamp(0.0, 0.05);
    _lastStepMs = nowMs;
    _sim.step(dt, nowMs);
    if (!_sim.wantActive && _sim.assembly <= 0.001) {
      _stopAllScheduling();
      return;
    }
    final wantHigh = _sim.isHighActivity(nowMs);
    final inHigh = _ticker?.isActive == true || _interactiveTimer != null;
    if (wantHigh != inHigh) {
      _syncScheduler();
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
    if (widget.reducedMotion || _isFlutterTest) {
      _sim.revealMix = _sim.targetReveal;
      _sim.richMix = _sim.targetRich;
    }

    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 2.5);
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
            devicePixelRatio: dpr,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

final class _KeplerSimulationState extends ChangeNotifier {
  static const List<String> _earthMarsCycleStd = [
    'probe',
    'earth',
    'mars',
    'l4',
    'apoapsis',
    'periapsis',
    'star:polaris',
    'star:navi',
  ];
  static const List<String> _earthMarsCycleRich = [
    'probe',
    'earth',
    'mars',
    'l4',
    'l5',
    'asc_node',
    'dso:m31',
    'periapsis',
    'apoapsis',
    'star:polaris',
    'dso:m51',
  ];
  static const List<String> _cislunarCycleStd = [
    'probe',
    'moon',
    'perilune',
    'tli',
    'em_l1',
    'star:polaris',
    'star:navi',
  ];
  static const List<String> _cislunarCycleRich = [
    'probe',
    'gateway',
    'moon',
    'em_l2',
    'em_l4',
    'em_l5',
    'perilune',
    'tli',
    'dso:m31',
    'star:polaris',
    'dso:m81',
  ];

  OrbitalSystemId system = OrbitalSystemId.earthMars;
  double targetRich = 0.0;
  double richMix = 0.0;

  bool pointerActive = false;
  Offset pointerLocal = Offset.zero;
  Offset targetNorm = Offset.zero;
  Offset norm = Offset.zero;

  // Single unified physical simulation clock (in simulated Earth days) per system
  final double jdStartBase = AstrodynamicsPlate.computeJulianDate();
  double earthMarsSimDays = AstrodynamicsPlate.earthMarsInitialSimDays;
  double cislunarSimDays = AstrodynamicsPlate.cislunarInitialSimDays;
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

  void triggerRepaint() => notifyListeners();

  List<String> get _activeCycle => switch (system) {
    OrbitalSystemId.earthMars =>
      richMix > 0.5 ? _earthMarsCycleRich : _earthMarsCycleStd,
    OrbitalSystemId.cislunar =>
      richMix > 0.5 ? _cislunarCycleRich : _cislunarCycleStd,
  };

  bool isHighActivity(double elapsedMs) {
    final camDelta =
        (targetNorm.dx - norm.dx).abs() + (targetNorm.dy - norm.dy).abs();
    final revealDelta = ((wantActive ? targetReveal : 0.0) - revealMix).abs();
    final richDelta = (targetRich - richMix).abs();
    return (assembly > 0.001 && assembly < 0.999) ||
        richDelta > 0.005 ||
        camDelta > 0.004 ||
        revealDelta > 0.005 ||
        (elapsedMs - lastPointerMoveMs) < 550.0;
  }

  void updatePointer(AtmospherePointerState state, {double? nowMs}) {
    pointerActive = state.active;
    pointerLocal = state.localPosition;
    targetNorm = state.normalized;
    lastPointerMoveMs = nowMs ?? this.nowMs;
  }

  static const int _maxMonoTextCacheEntries = 192;
  final Map<Object, TextPainter> _monoTextCache = <Object, TextPainter>{};

  // HiDPI GPU texture bakes for static sky & orbital ring layers so 120Hz/240Hz
  // redraws execute a single GPU blit instead of re-tessellating hundreds of
  // dashed paths and stipples on CPU every 4.17ms.
  ui.Image? _skyPlateImage;
  Object? _skyPlateKey;
  ui.Image? _ringsPlateImage;
  Object? _ringsPlateKey;

  ui.Image? obtainSkyPlate({
    required Object key,
    required int pixelWidth,
    required int pixelHeight,
    required double dpr,
    required void Function(Canvas canvas) draw,
  }) {
    if (_skyPlateImage != null && _skyPlateKey == key) {
      return _skyPlateImage;
    }
    _skyPlateImage?.dispose();
    _skyPlateImage = null;
    _skyPlateKey = null;
    if (pixelWidth <= 0 || pixelHeight <= 0) return null;
    final recorder = ui.PictureRecorder();
    final recCanvas = Canvas(recorder);
    recCanvas.scale(dpr, dpr);
    draw(recCanvas);
    final picture = recorder.endRecording();
    try {
      final img = picture.toImageSync(pixelWidth, pixelHeight);
      _skyPlateImage = img;
      _skyPlateKey = key;
      return img;
    } finally {
      picture.dispose();
    }
  }

  ui.Image? obtainRingsPlate({
    required Object key,
    required int pixelWidth,
    required int pixelHeight,
    required double dpr,
    required void Function(Canvas canvas) draw,
  }) {
    if (_ringsPlateImage != null && _ringsPlateKey == key) {
      return _ringsPlateImage;
    }
    _ringsPlateImage?.dispose();
    _ringsPlateImage = null;
    _ringsPlateKey = null;
    if (pixelWidth <= 0 || pixelHeight <= 0) return null;
    final recorder = ui.PictureRecorder();
    final recCanvas = Canvas(recorder);
    recCanvas.scale(dpr, dpr);
    draw(recCanvas);
    final picture = recorder.endRecording();
    try {
      final img = picture.toImageSync(pixelWidth, pixelHeight);
      _ringsPlateImage = img;
      _ringsPlateKey = key;
      return img;
    } finally {
      picture.dispose();
    }
  }

  void releaseBakedPlates() {
    _skyPlateImage?.dispose();
    _skyPlateImage = null;
    _skyPlateKey = null;
    _ringsPlateImage?.dispose();
    _ringsPlateImage = null;
    _ringsPlateKey = null;
  }

  TextPainter obtainMonoTextPainter(
    String text,
    Color color, {
    required double fontSize,
    required FontWeight fontWeight,
  }) {
    final key = (text, color.toARGB32(), fontSize, fontWeight.value);
    final existing = _monoTextCache.remove(key);
    if (existing != null) {
      _monoTextCache[key] = existing;
      return existing;
    }
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: PolyglotTypography.packagedMonoFamily,
          fontSize: fontSize,
          fontWeight: fontWeight,
          letterSpacing: 0.75,
          fontFeatures: const [FontFeature.tabularFigures()],
          color: color,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    if (_monoTextCache.length >= _maxMonoTextCacheEntries) {
      final oldestKey = _monoTextCache.keys.first;
      _monoTextCache.remove(oldestKey)?.dispose();
    }
    _monoTextCache[key] = tp;
    return tp;
  }

  @override
  void dispose() {
    releaseBakedPlates();
    for (final tp in _monoTextCache.values) {
      tp.dispose();
    }
    _monoTextCache.clear();
    super.dispose();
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

    final richT = 1.0 - math.exp(-dtSec * 4.5);
    richMix += (targetRich - richMix) * richT;
    if ((targetRich - richMix).abs() < 0.002) {
      richMix = targetRich;
    }

    final lerp = 1.0 - math.exp(-dtSec * 6.5);
    norm = Offset(
      norm.dx + (targetNorm.dx - norm.dx) * lerp,
      norm.dy + (targetNorm.dy - norm.dy) * lerp,
    );
    if ((targetNorm.dx - norm.dx).abs() + (targetNorm.dy - norm.dy).abs() <
        0.002) {
      norm = targetNorm;
    }

    final effectiveReveal = wantActive ? targetReveal : 0.0;
    final revealRate = effectiveReveal > revealMix ? 1.45 : 7.5;
    final revealT = 1.0 - math.exp(-dtSec * revealRate);
    revealMix += (effectiveReveal - revealMix) * revealT;
    if ((effectiveReveal - revealMix).abs() < 0.002) {
      revealMix = effectiveReveal;
    }

    // Step ONE unified physical simulation clock per system (zero per-body fudge factors!)
    if (system == OrbitalSystemId.earthMars) {
      earthMarsSimDays += dtSec * AstrodynamicsPlate.earthMarsDaysPerRealSec;
    } else {
      cislunarSimDays += dtSec * AstrodynamicsPlate.cislunarDaysPerRealSec;
    }

    final cycle = _activeCycle;
    if (nowMs - lastAutoSwitchMs > 5600.0) {
      autoCycleIndex = (autoCycleIndex + 1) % cycle.length;
      lastAutoSwitchMs = nowMs;
    }

    notifyListeners();
  }

  String get currentAutoId {
    final cycle = _activeCycle;
    return cycle[autoCycleIndex % cycle.length];
  }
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
    this.devicePixelRatio = 1.0,
  }) : super(repaint: sim);

  final _KeplerSimulationState sim;
  final bool isDark;
  final bool reducedMotion;
  final Color primaryTone;
  final Color orbitalTone;
  final Color textPrimary;
  final Color textMuted;
  final Color bgBase;
  final double devicePixelRatio;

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
    final richMix = sim.richMix;
    final curSystem = sim.system;
    final simDaysActive = curSystem == OrbitalSystemId.earthMars
        ? sim.earthMarsSimDays - AstrodynamicsPlate.earthMarsInitialSimDays
        : sim.cislunarSimDays - AstrodynamicsPlate.cislunarInitialSimDays;
    final jdSim = sim.jdStartBase + simDaysActive;
    final lunarPhase01 = AstrodynamicsPlate.computeLunarPhaseFraction(jdSim);

    // 2. Plane 0: Conformal J2000 North-Polar Stereographic Starfield (+ Rich Graticule, Extended Stars, Messier DSOs)
    final starShift = Offset(-sim.norm.dx * 10.0, -sim.norm.dy * 7.0);
    Offset projectStarBase(Offset p) =>
        Offset(offsetX + p.dx * scaleFit, offsetY + p.dy * scaleFit);
    Offset projectStar(Offset p) => projectStarBase(p) + starShift;

    void paintSkyBackdropVectors(Canvas targetCanvas, Offset shift) {
      if (richMix > 0.01 && starsP > 0.02) {
        final gratAlpha =
            (isDark ? 0.045 : 0.075) *
            (0.75 + 0.5 * sim.revealMix) *
            richMix *
            starsP;
        final polePos = projectStarBase(plate.graticule.pole) + shift;
        final gratPaint = Paint()
          ..color = textPrimary.withValues(alpha: gratAlpha.clamp(0.0, 1.0))
          ..strokeWidth = 0.7
          ..style = PaintingStyle.stroke;

        for (final ring in plate.graticule.declinationRings) {
          final rPx = ring.radius * scaleFit;
          final pts = <Offset>[
            for (var deg = 0; deg <= 360; deg += 6)
              Offset(
                polePos.dx + rPx * math.cos(deg * _degToRad),
                polePos.dy + rPx * math.sin(deg * _degToRad),
              ),
          ];
          _drawDashedPolyline(targetCanvas, pts, gratPaint, dash: 2.0, gap: 6.0);
        }
        final maxRad = math.sqrt(w * w + h * h) * 1.1;
        for (final mer in plate.graticule.raMeridians) {
          final start = Offset(
            polePos.dx + math.cos(mer.thetaRad) * 28.0,
            polePos.dy - math.sin(mer.thetaRad) * 28.0,
          );
          final end = Offset(
            polePos.dx + math.cos(mer.thetaRad) * maxRad,
            polePos.dy - math.sin(mer.thetaRad) * maxRad,
          );
          _drawDashedLine(targetCanvas, start, end, gratPaint, dash: 2.0, gap: 6.0);
        }
      }

      if (starsP > 0.02) {
        final asterismPaint = Paint()
          ..color = textPrimary.withValues(
            alpha: (isDark ? 0.095 : 0.19) * _stageP(asm, 0.16, 0.52),
          )
          ..strokeWidth = isDark ? 0.8 : 0.95
          ..style = PaintingStyle.stroke;
        for (final seg in plate.asterisms) {
          targetCanvas.drawLine(
            projectStarBase(seg.from) + shift,
            projectStarBase(seg.to) + shift,
            asterismPaint,
          );
        }

        if (richMix > 0.01) {
          final richAstPaint = Paint()
            ..color = textPrimary.withValues(
              alpha: (isDark ? 0.068 : 0.13) * _stageP(asm, 0.20, 0.58) * richMix,
            )
            ..strokeWidth = isDark ? 0.7 : 0.85
            ..style = PaintingStyle.stroke;
          for (final seg in plate.richAsterisms) {
            targetCanvas.drawLine(
              projectStarBase(seg.from) + shift,
              projectStarBase(seg.to) + shift,
              richAstPaint,
            );
          }
        }
      }
    }

    final steadyPlate =
        asm >= 0.999 &&
        (richMix <= 0.001 || richMix >= 0.999) &&
        (sim.revealMix <= 0.001 || sim.revealMix >= 0.999);
    if (steadyPlate) {
      const overscan = 16.0;
      final bakeW = w + overscan * 2.0;
      final bakeH = h + overscan * 2.0;
      final dpr = devicePixelRatio;
      final skyImg = sim.obtainSkyPlate(
        key: (
          w.round(),
          h.round(),
          (dpr * 100).round(),
          isDark,
          textPrimary.toARGB32(),
          richMix >= 0.5,
          sim.revealMix >= 0.5,
        ),
        pixelWidth: (bakeW * dpr).ceil(),
        pixelHeight: (bakeH * dpr).ceil(),
        dpr: dpr,
        draw: (recCanvas) {
          paintSkyBackdropVectors(recCanvas, const Offset(overscan, overscan));
        },
      );
      if (skyImg != null) {
        canvas.drawImageRect(
          skyImg,
          Rect.fromLTWH(
            0,
            0,
            skyImg.width.toDouble(),
            skyImg.height.toDouble(),
          ),
          Rect.fromLTWH(
            starShift.dx - overscan,
            starShift.dy - overscan,
            bakeW,
            bakeH,
          ),
          Paint()..filterQuality = FilterQuality.low,
        );
      }
    } else {
      paintSkyBackdropVectors(canvas, starShift);
    }

    final starBaseScale = isDark ? 1.0 : 0.92;
    final starRadiusScale = isDark ? 1.0 : 1.28;
    final lightWarmInk =
        Color.lerp(orbitalTone, textPrimary, 0.22) ?? orbitalTone;

    void drawStarList(
      List<ProjectedStar> list,
      double alphaScale,
      bool addTargets,
    ) {
      for (var si = 0; si < list.length; si++) {
        final s = list[si];
        final pos = projectStar(s.position);
        if (pos.dx < 8 || pos.dx > w - 8 || pos.dy < 8 || pos.dy > h - 8) {
          continue;
        }
        final staggerStart = (si / list.length) * 0.24;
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
        final alpha =
            (s.opacity * starBaseScale * calm * twinkle * starLocalP * alphaScale)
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
            Paint()
              ..color = starColor.withValues(
                alpha: (alpha * 0.22).clamp(0.0, 1.0),
              ),
          );
        }
        canvas.drawCircle(
          pos,
          starRadius,
          Paint()..color = starColor.withValues(alpha: alpha),
        );

        if (addTargets) {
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
      }
    }

    drawStarList(plate.stars, 1.0, true);
    if (richMix > 0.01) {
      drawStarList(plate.richStars, richMix * 0.92, richMix > 0.4);

      for (final dso in plate.messierObjects) {
        final pos = projectStar(dso.position);
        if (pos.dx < 18 || pos.dx > w - 18 || pos.dy < 18 || pos.dy > h - 18) {
          continue;
        }
        final calm = _heroCalmWeight(pos, size);
        final dsoAlpha =
            ((isDark ? 0.34 : 0.46) * calm * richMix * starsP).clamp(0.0, 1.0);
        if (dsoAlpha <= 0.01) continue;

        final dsoColor =
            dso.kind == DeepSkyKind.galaxy ? orbitalTone : textPrimary;
        final dsoPaint = Paint()
          ..color = dsoColor.withValues(alpha: dsoAlpha)
          ..strokeWidth = 0.85
          ..style = PaintingStyle.stroke;

        canvas.save();
        canvas.translate(pos.dx, pos.dy);
        if (dso.kind == DeepSkyKind.galaxy) {
          canvas.rotate(dso.angleDeg * _degToRad);
          canvas.drawOval(
            Rect.fromCenter(center: Offset.zero, width: 10.4, height: 4.6),
            dsoPaint,
          );
        } else if (dso.kind == DeepSkyKind.cluster) {
          final ringPts = <Offset>[
            for (var a = 0; a <= 360; a += 30)
              Offset(4.2 * math.cos(a * _degToRad), 4.2 * math.sin(a * _degToRad)),
          ];
          _drawDashedPolyline(canvas, ringPts, dsoPaint, dash: 1.5, gap: 2.2);
        } else {
          canvas.drawCircle(Offset.zero, 3.3, dsoPaint);
          canvas.drawLine(const Offset(-6, 0), const Offset(-3.3, 0), dsoPaint);
          canvas.drawLine(const Offset(3.3, 0), const Offset(6, 0), dsoPaint);
          canvas.drawLine(const Offset(0, -6), const Offset(0, -3.3), dsoPaint);
          canvas.drawLine(const Offset(0, 3.3), const Offset(0, 6), dsoPaint);
        }
        canvas.restore();

        if (richMix > 0.4) {
          targets.add(
            _TelemetryTarget(
              id: 'dso:${dso.id}',
              position: pos,
              title: 'DSO ${dso.catalogId} / ${dso.name}',
              subtitle:
                  'J2000 / ${dso.raText} ${dso.decText} / ${dso.distanceText}',
            ),
          );
        }
      }
    }

    final f1Proj = projOrb(0, 0, 0);

    void drawHeroCalmScrim() {
      final scrimMult = ((1.0 - sim.revealMix) * ringsP).clamp(0.0, 1.0);
      if (scrimMult <= 0.01) return;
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
          ).createShader(
            Rect.fromCircle(center: scrimCenter, radius: scrimRadius),
          ),
      );
    }

    void drawDiamond(Offset center, double dSize, double alpha, [Color? color]) {
      final diamond = Path()
        ..moveTo(center.dx, center.dy - dSize)
        ..lineTo(center.dx + dSize, center.dy)
        ..lineTo(center.dx, center.dy + dSize)
        ..lineTo(center.dx - dSize, center.dy)
        ..close();
      canvas.drawPath(diamond, Paint()..color = bgBase);
      canvas.drawPath(
        diamond,
        Paint()
          ..color = (color ?? orbitalTone).withValues(alpha: alpha.clamp(0.0, 1.0))
          ..strokeWidth = 1.15
          ..style = PaintingStyle.stroke,
      );
    }

    void drawProbeWithArrow(
      Offset pos,
      Offset tip,
      double alphaScale, {
      double arrowAlphaScale = 1.0,
    }) {
      if (alphaScale <= 0.02) return;
      final effArrow = alphaScale * arrowAlphaScale;
      if (effArrow > 0.02) {
        final sDelta = tip - pos;
        final slen = sDelta.distance == 0 ? 1.0 : sDelta.distance;
        final st = sDelta / slen;
        final sn = Offset(-st.dy, st.dx);
        final headScale = 0.5 + 0.5 * arrowAlphaScale;

        final velPaint = Paint()
          ..color = primaryTone.withValues(alpha: (0.84 * effArrow).clamp(0.0, 1.0))
          ..strokeWidth = 1.2
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke;
        canvas.drawLine(pos, tip, velPaint);
        canvas.drawPath(
          Path()
            ..moveTo(
              (tip - st * (5.2 * headScale) + sn * (2.6 * headScale)).dx,
              (tip - st * (5.2 * headScale) + sn * (2.6 * headScale)).dy,
            )
            ..lineTo(tip.dx, tip.dy)
            ..lineTo(
              (tip - st * (5.2 * headScale) - sn * (2.6 * headScale)).dx,
              (tip - st * (5.2 * headScale) - sn * (2.6 * headScale)).dy,
            ),
          velPaint,
        );
      }

      final pingPhase = reducedMotion ? 0.25 : ((now / 1000.0) % 3.2) / 3.2;
      canvas.drawCircle(
        pos,
        4.0 + pingPhase * 15.0,
        Paint()
          ..color = primaryTone.withValues(
            alpha: (1.0 - pingPhase) * (isDark ? 0.45 : 0.52) * alphaScale,
          )
          ..strokeWidth = 1.0
          ..style = PaintingStyle.stroke,
      );
      final dotScale = 0.65 + 0.35 * alphaScale;
      canvas.drawCircle(
        pos,
        7.0 * dotScale,
        Paint()
          ..color = primaryTone.withValues(
            alpha: (isDark ? 0.20 : 0.22) * alphaScale,
          ),
      );
      canvas.drawCircle(
        pos,
        2.8 * dotScale,
        Paint()..color = primaryTone.withValues(alpha: 0.96 * alphaScale),
      );
    }

    void drawProtractorTicks(
      Canvas targetCanvas,
      List<ProtractorTick> ticks,
      Offset focusOrigin,
      double startDeg,
      int sweepDeg,
    ) {
      final ticksP = _stageP(asm, 0.18, 0.78);
      if (ticksP <= 0.01) return;
      for (final tick in ticks) {
        final angleFromStart =
            (((startDeg - tick.angleDeg) % 360.0) + 360.0) % 360.0;
        if (angleFromStart > sweepDeg + 6.0) continue;
        final p0 = projOrb(
          tick.start.dx - focusOrigin.dx,
          tick.start.dy - focusOrigin.dy,
        );
        final p1 = projOrb(
          tick.end.dx - focusOrigin.dx,
          tick.end.dy - focusOrigin.dy,
        );
        final (alpha, strokeW) = switch (tick.tier) {
          ProtractorTickTier.major => (isDark ? 0.34 : 0.44, 1.15),
          ProtractorTickTier.medium => (isDark ? 0.23 : 0.32, 0.9),
          ProtractorTickTier.minor => (isDark ? 0.14 : 0.21, 0.85),
        };
        targetCanvas.drawLine(
          p0,
          p1,
          Paint()
            ..color = orbitalTone.withValues(alpha: alpha * ticksP)
            ..strokeWidth = strokeW
            ..strokeCap = StrokeCap.round,
        );
      }
    }

    double? liveBearingDeg;
    void drawPointerVernier(double vernierRadius) {
      if (!sim.pointerActive || !sim.wantActive || telemetryP <= 0.1) return;
      final hit = AstrodynamicsPlate.unprojectPointerToOrbitalPlane(
        screenPoint: sim.pointerLocal,
        camera: cam,
      );
      if (hit == null) return;
      liveBearingDeg = hit.azimuthDeg;
      final cos = math.cos(hit.azimuthRad);
      final sin = math.sin(hit.azimuthRad);
      final innerTick = projOrb(
        (vernierRadius - 7.0) * cos,
        (vernierRadius - 7.0) * sin,
      );
      final outerTick = projOrb(
        (vernierRadius + 13.0) * cos,
        (vernierRadius + 13.0) * sin,
      );
      final ringPt = projOrb(vernierRadius * cos, vernierRadius * sin);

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

    // ========================================================================
    // 3. Plane 1: Render Active Orbital System (Earth-Mars OR Cislunar)
    // ========================================================================
    final pointerSettledForBake =
        !sim.pointerActive || (now - sim.lastPointerMoveMs) > 1000.0;
    final canBakeStaticRings =
        steadyPlate &&
        pointerSettledForBake &&
        ((sim.targetNorm.dx - sim.norm.dx).abs() +
                (sim.targetNorm.dy - sim.norm.dy).abs() <
            0.002);

    void drawOrBakeStaticRings(void Function(Canvas targetCanvas) drawRings) {
      if (!canBakeStaticRings) {
        drawRings(canvas);
        return;
      }
      final dpr = devicePixelRatio;
      final ringsImg = sim.obtainRingsPlate(
        key: (
          w.round(),
          h.round(),
          (dpr * 100).round(),
          isDark,
          primaryTone.toARGB32(),
          orbitalTone.toARGB32(),
          textMuted.toARGB32(),
          curSystem,
          richMix >= 0.5,
          (pitchDeg * 20).round(),
          (yawDeg * 20).round(),
        ),
        pixelWidth: (w * dpr).ceil(),
        pixelHeight: (h * dpr).ceil(),
        dpr: dpr,
        draw: drawRings,
      );
      if (ringsImg != null) {
        canvas.drawImageRect(
          ringsImg,
          Rect.fromLTWH(
            0,
            0,
            ringsImg.width.toDouble(),
            ringsImg.height.toDouble(),
          ),
          Rect.fromLTWH(0, 0, w, h),
          Paint()..filterQuality = FilterQuality.low,
        );
      }
    }

    if (curSystem == OrbitalSystemId.earthMars) {
      void paintEarthMarsStaticRings(Canvas targetCanvas) {
        if (ringsP > 0.01) {
          final sweepDeg = math.max(2, (360.0 * ringsP).round());
          final ringAlphaScale = math.min(1.0, ringsP * 1.4);

          // Rich: Main Asteroid Belt stipples & Venus inner orbit
          if (richMix > 0.01) {
            final beltPaint = Paint()
              ..color = textMuted.withValues(
                alpha: (isDark ? 0.22 : 0.28) * richMix * ringAlphaScale,
              );
            for (final pt in plate.asteroidBeltPoints) {
              final ap = projOrb(pt.dx, pt.dy);
              if (ap.dx < 4 || ap.dx > w - 4 || ap.dy < 4 || ap.dy > h - 4) {
                continue;
              }
              targetCanvas.drawRect(
                Rect.fromLTWH(ap.dx - 0.6, ap.dy - 0.6, 1.2, 1.2),
                beltPaint,
              );
            }

            final venusPts = <Offset>[
              for (var step = 0; step <= sweepDeg; step += 2)
                projOrb(
                  plate.rVenus * math.cos(step * _degToRad),
                  plate.rVenus * math.sin(step * _degToRad),
                ),
            ];
            _drawDashedPolyline(
              targetCanvas,
              venusPts,
              Paint()
                ..color = orbitalTone.withValues(
                  alpha: (isDark ? 0.10 : 0.15) * richMix * ringAlphaScale,
                )
                ..strokeWidth = 0.85
                ..style = PaintingStyle.stroke,
              dash: 2.0,
              gap: 6.5,
            );
          }

          final r1Path = Path();
          final r2Path = Path();
          for (var step = 0; step <= sweepDeg; step += 1) {
            final rad1 = (plate.omegaDeg + step) * _degToRad;
            final rad2 = (plate.omegaDeg + 180.0 - step) * _degToRad;
            final p1 = projOrb(
              plate.r1 * math.cos(rad1),
              plate.r1 * math.sin(rad1),
            );
            final p2 = projOrb(
              plate.r2 * math.cos(rad2),
              plate.r2 * math.sin(rad2),
            );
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

          targetCanvas.drawPath(
            r1Path,
            Paint()
              ..color = orbitalTone.withValues(
                alpha: (isDark ? 0.16 : 0.22) * ringAlphaScale,
              )
              ..strokeWidth = 1.0
              ..style = PaintingStyle.stroke,
          );
          targetCanvas.drawPath(
            r2Path,
            Paint()
              ..color = orbitalTone.withValues(
                alpha: (isDark ? 0.22 : 0.30) * ringAlphaScale,
              )
              ..strokeWidth = 1.1
              ..style = PaintingStyle.stroke,
          );

          // Rich: 3D Inclined Reference Ring (7.5 deg) + Line of Nodes
          if (richMix > 0.01) {
            final incCount =
                math.max(2, (plate.inclinedRing3D.length * ringsP).round());
            final incPts = <Offset>[
              for (var i = 0; i < incCount; i++)
                projOrb(
                  plate.inclinedRing3D[i].x,
                  plate.inclinedRing3D[i].y,
                  plate.inclinedRing3D[i].z,
                ),
            ];
            _drawDashedPolyline(
              targetCanvas,
              incPts,
              Paint()
                ..color = primaryTone.withValues(
                  alpha: (isDark ? 0.16 : 0.22) * richMix * ringAlphaScale,
                )
                ..strokeWidth = 0.9
                ..style = PaintingStyle.stroke,
              dash: 3.0,
              gap: 6.0,
            );
            final an3D = projOrb(
              plate.ascendingNode.x,
              plate.ascendingNode.y,
              0.0,
            );
            final dn3D = projOrb(
              plate.descendingNode.x,
              plate.descendingNode.y,
              0.0,
            );
            _drawDashedLine(
              targetCanvas,
              an3D,
              dn3D,
              Paint()
                ..color = primaryTone.withValues(
                  alpha: (isDark ? 0.11 : 0.16) * richMix * ringAlphaScale,
                )
                ..strokeWidth = 0.85,
              dash: 2.0,
              gap: 8.0,
            );
          }

          drawProtractorTicks(
            targetCanvas,
            plate.protractorTicks,
            plate.focus,
            plate.omegaDeg + 180.0,
            sweepDeg,
          );
        }

        // Ecliptic Polar Normal Axis (+Z stem through focus F1)
        if (ringsP > 0.05) {
          final zNorth = projOrb(0, 0, 48 * ringsP);
          final zSouth = projOrb(0, 0, -26 * ringsP);
          _drawDashedLine(
            targetCanvas,
            zSouth,
            zNorth,
            Paint()
              ..color = orbitalTone.withValues(
                alpha: (isDark ? 0.17 : 0.24) * ringsP,
              )
              ..strokeWidth = 0.95
              ..style = PaintingStyle.stroke,
            dash: 2.0,
            gap: 4.5,
          );
          targetCanvas.drawCircle(
            f1Proj,
            2.0 * ringsP,
            Paint()
              ..color = orbitalTone.withValues(
                alpha: (isDark ? 0.24 : 0.32) * ringsP,
              ),
          );
        }
      }

      drawOrBakeStaticRings(paintEarthMarsStaticRings);

      final emLive = AstrodynamicsPlate.evaluateEarthMarsSystemAtDays(
        sim.earthMarsSimDays,
      );
      final cosOm = math.cos(emLive.deltaOmegaRad);
      final sinOm = math.sin(emLive.deltaOmegaRad);
      Offset projEm(double ox, double oy) =>
          projOrb(ox * cosOm - oy * sinOm, ox * sinOm + oy * cosOm);

      final peri3D = projOrb(emLive.periapsisRel.dx, emLive.periapsisRel.dy);
      final apo3D = projOrb(emLive.apoapsisRel.dx, emLive.apoapsisRel.dy);
      final earth3D = projOrb(emLive.earthRel.dx, emLive.earthRel.dy);
      final mars3D = projOrb(emLive.marsRel.dx, emLive.marsRel.dy);
      final l43D = projOrb(emLive.l4Rel.dx, emLive.l4Rel.dy);
      final l53D = projOrb(emLive.l5Rel.dx, emLive.l5Rel.dy);

      final ellipseAlpha = emLive.ellipseOpacity;
      if (conicP > 0.01) {
        // Rich: Equal-Area Kepler's 2nd Law Sectors (fades cleanly with transfer ellipse)
        if (richMix > 0.01 && ellipseAlpha > 0.01) {
          final sectorPaint = Paint()
            ..color = orbitalTone.withValues(
              alpha:
                  ((isDark ? 0.045 : 0.06) *
                          ellipseAlpha *
                          (0.7 + 0.7 * sim.revealMix) *
                          richMix *
                          conicP)
                      .clamp(0.0, 1.0),
            );
          for (final span in const [(-11.0, 11.0, 2.0), (175.15, 184.85, 1.2)]) {
            final wedge = Path()..moveTo(f1Proj.dx, f1Proj.dy);
            for (var nu = span.$1; nu <= span.$2 + 0.01; nu += span.$3) {
              final kp = AstrodynamicsPlate.evaluateKeplerPoint(
                focus: plate.focus,
                semiLatusRectum: plate.semiLatusRectum,
                eccentricity: plate.eccentricity,
                omegaDeg: plate.omegaDeg,
                nuDeg: (nu + 360.0) % 360.0,
              );
              final pp = projEm(
                kp.position.dx - plate.focus.dx,
                kp.position.dy - plate.focus.dy,
              );
              wedge.lineTo(pp.dx, pp.dy);
            }
            wedge.close();
            canvas.drawPath(wedge, sectorPaint);
          }
        }

        if (ellipseAlpha > 0.01) {
          _drawDashedLine(
            canvas,
            projOrb(emLive.periapsisRel.dx * conicP, emLive.periapsisRel.dy * conicP),
            projOrb(emLive.apoapsisRel.dx * conicP, emLive.apoapsisRel.dy * conicP),
            Paint()
              ..color = orbitalTone.withValues(
                alpha: (isDark ? 0.14 : 0.20) * ellipseAlpha * conicP,
              )
              ..strokeWidth = 0.95,
            dash: 2.5,
            gap: 7.0,
          );
        }
        // Sun-Mars equilateral Trojan legs co-orbiting with live Mars!
        final l4LegPaint = Paint()
          ..color = orbitalTone.withValues(
            alpha: (isDark ? 0.17 : 0.25) * conicP,
          )
          ..strokeWidth = 0.95;
        _drawDashedLine(
          canvas,
          f1Proj,
          projOrb(emLive.l4Rel.dx * conicP, emLive.l4Rel.dy * conicP),
          l4LegPaint,
          dash: 3.0,
          gap: 6.5,
        );
        _drawDashedLine(
          canvas,
          mars3D,
          projOrb(
            emLive.marsRel.dx + (emLive.l4Rel.dx - emLive.marsRel.dx) * conicP,
            emLive.marsRel.dy + (emLive.l4Rel.dy - emLive.marsRel.dy) * conicP,
          ),
          l4LegPaint,
          dash: 3.0,
          gap: 6.5,
        );
        if (richMix > 0.01) {
          final l5LegPaint = Paint()
            ..color = orbitalTone.withValues(
              alpha: (isDark ? 0.17 : 0.25) * conicP * richMix,
            )
            ..strokeWidth = 0.95;
          _drawDashedLine(
            canvas,
            f1Proj,
            projOrb(
              emLive.l5Rel.dx * conicP * richMix,
              emLive.l5Rel.dy * conicP * richMix,
            ),
            l5LegPaint,
            dash: 3.0,
            gap: 6.5,
          );
          _drawDashedLine(
            canvas,
            mars3D,
            projOrb(
              emLive.marsRel.dx +
                  (emLive.l5Rel.dx - emLive.marsRel.dx) * conicP * richMix,
              emLive.marsRel.dy +
                  (emLive.l5Rel.dy - emLive.marsRel.dy) * conicP * richMix,
            ),
            l5LegPaint,
            dash: 3.0,
            gap: 6.5,
          );
        }

        // Dynamic Hohmann Ellipse (fades out completed arc -> reveals upcoming window smoothly)
        if (ellipseAlpha > 0.01) {
          final transferCount =
              math.max(2, (plate.transferArcPoints.length * conicP).round());
          final returnCount =
              math.max(2, (plate.returnArcPoints.length * conicP).round());
          final transfer3D = <Offset>[
            for (var i = 0; i < transferCount; i++)
              projEm(
                plate.transferArcPoints[i].dx - plate.focus.dx,
                plate.transferArcPoints[i].dy - plate.focus.dy,
              ),
          ];
          final return3D = <Offset>[
            for (var i = 0; i < returnCount; i++)
              projEm(
                plate.returnArcPoints[i].dx - plate.focus.dx,
                plate.returnArcPoints[i].dy - plate.focus.dy,
              ),
          ];

          final highlightOutbound = emLive.highlightOutbound;

          _drawDashedPolyline(
            canvas,
            highlightOutbound ? return3D : transfer3D,
            Paint()
              ..color = orbitalTone.withValues(
                alpha: (isDark ? 0.14 : 0.21) * ellipseAlpha * conicP,
              )
              ..strokeWidth = 1.0
              ..strokeCap = StrokeCap.round
              ..style = PaintingStyle.stroke,
            dash: 2.0,
            gap: 7.5,
          );
          _drawDashedPolyline(
            canvas,
            highlightOutbound ? transfer3D : return3D,
            Paint()
              ..color = orbitalTone.withValues(
                alpha: (isDark ? 0.42 : 0.54) * ellipseAlpha * conicP,
              )
              ..strokeWidth = 1.05 + 0.30 * ellipseAlpha
              ..strokeCap = StrokeCap.round
              ..style = PaintingStyle.stroke,
            dash: 5.0,
            gap: 6.0,
            phase: reducedMotion ? 0.0 : ((now / 1000.0) * 5.0) % 11.0,
          );
        }
      }

      drawHeroCalmScrim();

      if (nodesP > 0.02) {
        drawDiamond(l43D, 4.5 * nodesP, (isDark ? 0.68 : 0.80) * nodesP);

        // Live revolving Earth (365.26 d) & Mars (686.98 d) visible in BOTH standard & rich!
        final earthStroke = Paint()
          ..color = textPrimary.withValues(
            alpha: (isDark ? 0.84 : 0.90) * nodesP,
          )
          ..strokeWidth = 1.2
          ..style = PaintingStyle.stroke;
        canvas.drawCircle(earth3D, 4.2 * nodesP, Paint()..color = bgBase);
        canvas.drawCircle(earth3D, 4.2 * nodesP, earthStroke);
        canvas.drawCircle(
          earth3D,
          1.5 * nodesP,
          Paint()..color = earthStroke.color,
        );

        final marsStroke = Paint()
          ..color = primaryTone.withValues(
            alpha: (isDark ? 0.86 : 0.92) * nodesP,
          )
          ..strokeWidth = 1.2
          ..style = PaintingStyle.stroke;
        canvas.drawCircle(mars3D, 4.0 * nodesP, Paint()..color = bgBase);
        canvas.drawCircle(mars3D, 4.0 * nodesP, marsStroke);
        canvas.drawCircle(
          mars3D,
          1.5 * nodesP,
          Paint()..color = marsStroke.color,
        );

        if (richMix > 0.01) {
          final venus3D = projOrb(emLive.venusRel.dx, emLive.venusRel.dy);
          canvas.drawCircle(venus3D, 2.8 * nodesP, Paint()..color = bgBase);
          canvas.drawCircle(
            venus3D,
            2.8 * nodesP,
            Paint()
              ..color = orbitalTone.withValues(
                alpha: (isDark ? 0.58 : 0.68) * richMix * nodesP,
              )
              ..strokeWidth = 1.0
              ..style = PaintingStyle.stroke,
          );

          drawDiamond(
            l53D,
            4.5 * nodesP * richMix,
            (isDark ? 0.68 : 0.80) * nodesP * richMix,
          );
          final an3D = projOrb(
            plate.ascendingNode.x,
            plate.ascendingNode.y,
            0.0,
          );
          final dn3D = projOrb(
            plate.descendingNode.x,
            plate.descendingNode.y,
            0.0,
          );
          drawDiamond(
            an3D,
            3.3 * nodesP * richMix,
            (isDark ? 0.55 : 0.68) * nodesP * richMix,
            primaryTone,
          );
          drawDiamond(
            dn3D,
            3.3 * nodesP * richMix,
            (isDark ? 0.45 : 0.58) * nodesP * richMix,
            primaryTone,
          );
          if (richMix > 0.4) {
            targets.addAll([
              _TelemetryTarget(
                id: 'venus',
                position: venus3D,
                title: 'VENUS / SOL-II',
                subtitle: '0.723 AU / T=224.7D / V=35.02 KM/S',
              ),
              _TelemetryTarget(
                id: 'l5',
                position: l53D,
                title: 'CR3BP L5 / TROJAN',
                subtitle: 'ANG -60.0 DEG / CO-ORBITAL MARS / 1.524 AU',
              ),
              _TelemetryTarget(
                id: 'asc_node',
                position: an3D,
                title: 'ASCENDING NODE / OMEGA',
                subtitle: 'INC 7.5 DEG REF / 3D ECLIPTIC CROSS',
              ),
              _TelemetryTarget(
                id: 'desc_node',
                position: dn3D,
                title: 'DESCENDING NODE / OMEGA',
                subtitle: 'INC 7.5 DEG REF / 3D ECLIPTIC CROSS',
              ),
            ]);
          }
        }

        if (ellipseAlpha > 0.01) {
          final pTx =
              plate.periapsis.tangent.dx * cosOm - plate.periapsis.tangent.dy * sinOm;
          final pTy =
              plate.periapsis.tangent.dx * sinOm + plate.periapsis.tangent.dy * cosOm;
          final aTx =
              plate.apoapsis.tangent.dx * cosOm - plate.apoapsis.tangent.dy * sinOm;
          final aTy =
              plate.apoapsis.tangent.dx * sinOm + plate.apoapsis.tangent.dy * cosOm;
          final burnAlpha = nodesP * ellipseAlpha * 0.88;

          _drawApsisNode(
            canvas,
            peri3D,
            projOrb(
              emLive.periapsisRel.dx + pTx * 14.0 * nodesP,
              emLive.periapsisRel.dy + pTy * 14.0 * nodesP,
            ),
            2.8 * nodesP,
            burnAlpha,
          );
          _drawApsisNode(
            canvas,
            apo3D,
            projOrb(
              emLive.apoapsisRel.dx + aTx * 14.0 * nodesP,
              emLive.apoapsisRel.dy + aTy * 14.0 * nodesP,
            ),
            3.0 * nodesP,
            burnAlpha,
          );
        }
      }

      final isReturnStage = !emLive.highlightOutbound;
      targets.addAll([
        _TelemetryTarget(
          id: 'earth',
          position: earth3D,
          title: 'EARTH / M1 SOL-III',
          subtitle:
              '1.000 AU / T=365.3D / PH ${emLive.phaseDiffDeg.toStringAsFixed(1)} DEG',
        ),
        _TelemetryTarget(
          id: 'mars',
          position: mars3D,
          title: 'MARS / M2 SOL-IV',
          subtitle: '1.524 AU / T=687.0D / V=24.13 KM/S',
        ),
        _TelemetryTarget(
          id: 'l4',
          position: l43D,
          title: 'CR3BP L4 / TROJAN',
          subtitle: 'ANG +60.0 DEG / CO-ORBITAL MARS / 1.524 AU',
        ),
        _TelemetryTarget(
          id: 'periapsis',
          position: peri3D,
          title: isReturnStage
              ? 'PERIAPSIS / EARTH ARRIVAL'
              : 'PERIAPSIS / DV1 BURN',
          subtitle: 'R1=1.000 AU / V=32.73 KM/S / +2.94',
        ),
        _TelemetryTarget(
          id: 'apoapsis',
          position: apo3D,
          title: isReturnStage
              ? 'APOAPSIS / RETURN BURN'
              : 'APOAPSIS / DV2 INSERT',
          subtitle: 'R2=1.524 AU / V=21.48 KM/S / +2.65',
        ),
      ]);

      drawPointerVernier(plate.r2);

      // Live Spacecraft Probe (exact NASA Conjunction-Class round-trip mission!)
      final cRel = emLive.probeRel;
      final craft3D = projOrb(cRel.dx, cRel.dy);

      var dsnSubtitleSeg = '';
      if (richMix > 0.01 && nodesP > 0.02) {
        final dsnDistAu = (cRel - emLive.earthRel).distance / plate.r1;
        if (dsnDistAu > 0.02) {
          dsnSubtitleSeg =
              ' / OWLT ${AstrodynamicsPlate.formatLightTime(dsnDistAu * AstrodynamicsPlate.auLightTimeSec)}';
        }

        // Phase angle arc
        final phaseArcR = plate.r1 * 0.62;
        final arcSpan = emLive.phaseDiffDeg <= 180.0
            ? emLive.phaseDiffDeg
            : emLive.phaseDiffDeg - 360.0;
        final arcSteps = math.max(8, (arcSpan.abs() / 4.0).round());
        final phasePts = <Offset>[
          for (var i = 0; i <= arcSteps; i++)
            projOrb(
              phaseArcR *
                  math.cos(
                    (emLive.earthAngleDeg + (arcSpan * i) / arcSteps) * _degToRad,
                  ),
              phaseArcR *
                  math.sin(
                    (emLive.earthAngleDeg + (arcSpan * i) / arcSteps) * _degToRad,
                  ),
            ),
        ];
        _drawDashedPolyline(
          canvas,
          phasePts,
          Paint()
            ..color = orbitalTone.withValues(
              alpha: (isDark ? 0.16 : 0.24) * richMix * nodesP,
            )
            ..strokeWidth = 0.85
            ..style = PaintingStyle.stroke,
          dash: 2.0,
          gap: 4.0,
        );

        // Earth -> Probe DSN Optical / RF Link (fades smoothly with Earth separation distance)
        final dsnT = ((dsnDistAu - 0.02) / 0.12).clamp(0.0, 1.0);
        final dsnFade = dsnT * dsnT * (3.0 - 2.0 * dsnT);
        if (dsnFade > 0.01) {
          _drawDashedPolyline(
            canvas,
            [earth3D, craft3D],
            Paint()
              ..color = primaryTone.withValues(
                alpha: (isDark ? 0.24 : 0.32) *
                    (0.75 + 0.35 * sim.revealMix) *
                    richMix *
                    nodesP *
                    dsnFade,
              )
              ..strokeWidth = 0.85
              ..style = PaintingStyle.stroke,
            dash: 1.5,
            gap: 5.0,
            phase: reducedMotion ? 0.0 : ((now / 1000.0) * 12.0) % 6.5,
          );
        }

        // Exact Equal-Time Isochrone Trail (fades in behind departing probe & dissipates into planet on capture)
        if (emLive.trailFadeOpacity > 0.01) {
          for (var ti = 1; ti <= 12; ti++) {
            final dtBack = ti * 8.0;
            final double beadFade;
            if (emLive.isTransferActive) {
              final age = emLive.transferElapsedDays - dtBack;
              if (age <= 0.0) break;
              final bt = (age / 6.0).clamp(0.0, 1.0);
              beadFade = bt * bt * (3.0 - 2.0 * bt);
            } else {
              final beforeCapture = dtBack - emLive.stayElapsedDays;
              if (beforeCapture <= 0.0) continue;
              final bt = (beforeCapture / 5.0).clamp(0.0, 1.0);
              beadFade = emLive.trailFadeOpacity * bt * bt * (3.0 - 2.0 * bt);
            }
            final past = AstrodynamicsPlate.evaluateEarthMarsSystemAtDays(
              sim.earthMarsSimDays - dtBack,
            );
            final pt3D = projOrb(past.probeRel.dx, past.probeRel.dy);
            canvas.drawCircle(
              pt3D,
              1.45 * (1.0 - ti / 24.0),
              Paint()
                ..color = primaryTone.withValues(
                  alpha: (1.0 - ti / 13.0) *
                      (isDark ? 0.52 : 0.62) *
                      richMix *
                      nodesP *
                      beadFade,
                ),
            );
          }
        }
      }

      // Static dashed parking-orbit ring (smoothly settles on arrival, releases on departure; still during stay)
      if (emLive.parkingRingOpacity > 0.01 && nodesP > 0.02) {
        final park3D = projOrb(
          emLive.parkingCenterRel.dx,
          emLive.parkingCenterRel.dy,
        );
        final parkR = 8.5 * nodesP * emLive.parkingRingRadiusScale;
        final parkAlpha = nodesP * emLive.parkingRingOpacity;
        canvas.drawCircle(
          park3D,
          parkR,
          Paint()
            ..color = primaryTone.withValues(
              alpha: (isDark ? 0.12 : 0.14) * parkAlpha,
            ),
        );
        final parkPts = <Offset>[
          for (var deg = 0; deg <= 360; deg += 15)
            Offset(
              park3D.dx + parkR * math.cos(deg * _degToRad),
              park3D.dy + parkR * math.sin(deg * _degToRad),
            ),
        ];
        _drawDashedPolyline(
          canvas,
          parkPts,
          Paint()
            ..color = primaryTone.withValues(
              alpha: (isDark ? 0.66 : 0.78) * parkAlpha,
            )
            ..strokeWidth = 1.0
            ..style = PaintingStyle.stroke,
          dash: 2.5,
          gap: 3.0,
        );
      }

      // Transfer probe & velocity vector (smoothly emerges on separation, retracts & merges on capture)
      if (emLive.probeVisibility > 0.01 && nodesP > 0.02) {
        final speedNorm = (emLive.probeSpeedKmS - 20.0) / 14.0;
        final velVecLen =
            (18.0 + speedNorm * 16.0) * nodesP * emLive.velocityVectorScale;
        final velTip3D = projOrb(
          cRel.dx + emLive.probeTangent.dx * velVecLen,
          cRel.dy + emLive.probeTangent.dy * velVecLen,
        );
        drawProbeWithArrow(
          craft3D,
          velTip3D,
          nodesP * emLive.probeVisibility,
          arrowAlphaScale: emLive.velocityVectorScale,
        );
      }

      final remDaysStr = '${emLive.phaseRemainingDays.ceil()}D';
      final probeTitle = switch (emLive.missionPhase) {
        EarthMarsMissionPhase.outbound => 'KEPLER PROBE / OUTBOUND T-$remDaysStr',
        EarthMarsMissionPhase.marsStay => 'MARS ORBIT / RETURN T-$remDaysStr',
        EarthMarsMissionPhase.returnLeg => 'KEPLER PROBE / RETURN T-$remDaysStr',
        EarthMarsMissionPhase.earthPark => 'EARTH PARK / LAUNCH T-$remDaysStr',
      };
      final probeSubtitle = emLive.isTransferActive
          ? 'V=${emLive.probeSpeedKmS.toStringAsFixed(2)} KM/S / R=${emLive.probeRAu.toStringAsFixed(3)} AU$dsnSubtitleSeg'
          : 'WAITING SYNODIC WINDOW / PH ${emLive.phaseDiffDeg.toStringAsFixed(1)} DEG$dsnSubtitleSeg';

      targets.add(
        _TelemetryTarget(
          id: 'probe',
          position: craft3D,
          title: probeTitle,
          subtitle: probeSubtitle,
          isPrimary: true,
        ),
      );
    } else {
      // --- SYSTEM B: CISLUNAR (EARTH -> MOON APOLLO / ARTEMIS, Unified Global Clock) ---
      final cis = CislunarPlate.instance;
      final cisLive = CislunarPlate.evaluateSystemAtDays(sim.cislunarSimDays);
      final cosRot = math.cos(cisLive.deltaAngleRad);
      final sinRot = math.sin(cisLive.deltaAngleRad);
      Offset projCis(double ox, double oy, [double oz = 0.0]) =>
          projOrb(ox * cosRot - oy * sinRot, ox * sinRot + oy * cosRot, oz);

      void paintCislunarStaticRings(Canvas targetCanvas) {
        if (ringsP > 0.01) {
          final sweepDeg = math.max(2, (360.0 * ringsP).round());
          final ringAlphaScale = math.min(1.0, ringsP * 1.4);

          final leoPath = Path();
          final moonRingPath = Path();
          for (var step = 0; step <= sweepDeg; step += 1) {
            final radLeo = (cis.moonAngleDeg + 180.0 + step) * _degToRad;
            final radMoon = (cis.moonAngleDeg - step) * _degToRad;
            final p1 = projOrb(
              cis.rLeo * math.cos(radLeo),
              cis.rLeo * math.sin(radLeo),
            );
            final p2 = projOrb(
              cis.rMoon * math.cos(radMoon),
              cis.rMoon * math.sin(radMoon),
            );
            if (step == 0) {
              leoPath.moveTo(p1.dx, p1.dy);
              moonRingPath.moveTo(p2.dx, p2.dy);
            } else {
              leoPath.lineTo(p1.dx, p1.dy);
              moonRingPath.lineTo(p2.dx, p2.dy);
            }
          }
          if (sweepDeg >= 360) {
            leoPath.close();
            moonRingPath.close();
          }
          targetCanvas.drawPath(
            leoPath,
            Paint()
              ..color = orbitalTone.withValues(
                alpha: (isDark ? 0.20 : 0.28) * ringAlphaScale,
              )
              ..strokeWidth = 1.0
              ..style = PaintingStyle.stroke,
          );
          targetCanvas.drawPath(
            moonRingPath,
            Paint()
              ..color = orbitalTone.withValues(
                alpha: (isDark ? 0.22 : 0.30) * ringAlphaScale,
              )
              ..strokeWidth = 1.1
              ..style = PaintingStyle.stroke,
          );

          drawProtractorTicks(
            targetCanvas,
            cis.protractorTicks,
            Offset.zero,
            cis.moonAngleDeg,
            sweepDeg,
          );
        }

        // Earth Focus Polar Axis
        if (ringsP > 0.05) {
          final zNorth = projOrb(0, 0, 52 * ringsP);
          final zSouth = projOrb(0, 0, -26 * ringsP);
          _drawDashedLine(
            targetCanvas,
            zSouth,
            zNorth,
            Paint()
              ..color = orbitalTone.withValues(
                alpha: (isDark ? 0.17 : 0.24) * ringsP,
              )
              ..strokeWidth = 0.95,
            dash: 2.0,
            gap: 4.5,
          );
        }
      }

      drawOrBakeStaticRings(paintCislunarStaticRings);

      // Earth Focus Emblem
      if (ringsP > 0.05) {
        canvas.drawCircle(f1Proj, 5.2 * ringsP, Paint()..color = bgBase);
        canvas.drawCircle(
          f1Proj,
          5.2 * ringsP,
          Paint()
            ..color = orbitalTone.withValues(alpha: (isDark ? 0.66 : 0.78) * ringsP)
            ..strokeWidth = 1.15
            ..style = PaintingStyle.stroke,
        );
        canvas.drawCircle(
          f1Proj,
          2.0 * ringsP,
          Paint()
            ..color = orbitalTone.withValues(alpha: (isDark ? 0.66 : 0.78) * ringsP),
        );
      }

      final moon3D = projOrb(cisLive.moonRel.dx, cisLive.moonRel.dy);
      final l13D = projOrb(cisLive.l1.dx, cisLive.l1.dy);
      final l23D = projOrb(cisLive.l2.dx, cisLive.l2.dy);
      final l33D = projOrb(cisLive.l3.dx, cisLive.l3.dy);
      final l43D = projOrb(cisLive.l4.dx, cisLive.l4.dy);
      final l53D = projOrb(cisLive.l5.dx, cisLive.l5.dy);
      final tli3D = projOrb(cisLive.tliPoint.dx, cisLive.tliPoint.dy);
      final peri3D = projOrb(cisLive.perilunePoint.dx, cisLive.perilunePoint.dy);

      if (conicP > 0.01) {
        final l3Span = (richMix > 0.05 ? richMix : 0.25) * conicP;
        _drawDashedLine(
          canvas,
          projOrb(cisLive.l3.dx * l3Span, cisLive.l3.dy * l3Span),
          projOrb(cisLive.l2.dx * conicP, cisLive.l2.dy * conicP),
          Paint()
            ..color = orbitalTone.withValues(
              alpha: (isDark ? 0.15 : 0.22) * conicP,
            )
            ..strokeWidth = 0.9,
          dash: 2.5,
          gap: 7.0,
        );

        // Rich: Roche lobes, L4/L5 legs, DRO, 3D NRHO, Queqiao dual-hop relay (all co-rotating with Moon!)
        if (richMix > 0.01) {
          final rochePaint = Paint()
            ..color = textPrimary.withValues(
              alpha: ((isDark ? 0.10 : 0.15) *
                      (0.75 + 0.45 * sim.revealMix) *
                      richMix *
                      conicP)
                  .clamp(0.0, 1.0),
            )
            ..strokeWidth = 0.75
            ..style = PaintingStyle.stroke;
          _drawDashedPolyline(
            canvas,
            [for (final p in cis.rocheEarthLobe) projCis(p.dx, p.dy)],
            rochePaint,
            dash: 1.5,
            gap: 5.5,
          );
          _drawDashedPolyline(
            canvas,
            [for (final p in cis.rocheMoonLobe) projCis(p.dx, p.dy)],
            rochePaint,
            dash: 1.5,
            gap: 5.5,
          );

          final triPaint = Paint()
            ..color = orbitalTone.withValues(
              alpha: (isDark ? 0.14 : 0.20) * richMix * conicP,
            )
            ..strokeWidth = 0.9;
          _drawDashedLine(canvas, f1Proj, l43D, triPaint, dash: 3.0, gap: 6.5);
          _drawDashedLine(canvas, l43D, moon3D, triPaint, dash: 3.0, gap: 6.5);
          _drawDashedLine(canvas, f1Proj, l53D, triPaint, dash: 3.0, gap: 6.5);
          _drawDashedLine(canvas, l53D, moon3D, triPaint, dash: 3.0, gap: 6.5);

          _drawDashedPolyline(
            canvas,
            [for (final p in cis.droPoints) projCis(p.dx, p.dy)],
            Paint()
              ..color = orbitalTone.withValues(
                alpha: (isDark ? 0.24 : 0.32) * richMix * conicP,
              )
              ..strokeWidth = 0.95
              ..style = PaintingStyle.stroke,
            dash: 3.5,
            gap: 5.0,
          );

          final nrhoCount =
              math.max(2, (cis.nrhoPoints3D.length * conicP).round());
          _drawDashedPolyline(
            canvas,
            [
              for (var i = 0; i < nrhoCount; i++)
                projCis(
                  cis.nrhoPoints3D[i].x,
                  cis.nrhoPoints3D[i].y,
                  cis.nrhoPoints3D[i].z,
                ),
            ],
            Paint()
              ..color = primaryTone.withValues(
                alpha: (isDark ? 0.46 : 0.56) * richMix * conicP,
              )
              ..strokeWidth = 1.15
              ..strokeCap = StrokeCap.round
              ..style = PaintingStyle.stroke,
            dash: 4.0,
            gap: 4.5,
            phase: reducedMotion ? 0.0 : ((now / 1000.0) * 8.0) % 8.5,
          );

          // Queqiao-style dual-hop relay arc (Earth -> high-Z arch -> EM-L2 -> Moon)
          final relayCtrl = projOrb(
            cisLive.moonRel.dx * 0.65,
            cisLive.moonRel.dy * 0.65,
            62.0,
          );
          final relayPts = <Offset>[
            for (var i = 0; i <= 24; i++)
              () {
                final t = i / 24.0;
                final mt = 1.0 - t;
                return Offset(
                  mt * mt * f1Proj.dx +
                      2 * mt * t * relayCtrl.dx +
                      t * t * l23D.dx,
                  mt * mt * f1Proj.dy +
                      2 * mt * t * relayCtrl.dy +
                      t * t * l23D.dy,
                );
              }(),
            moon3D,
          ];
          _drawDashedPolyline(
            canvas,
            relayPts,
            Paint()
              ..color = primaryTone.withValues(
                alpha: ((isDark ? 0.24 : 0.32) *
                        (0.75 + 0.35 * sim.revealMix) *
                        richMix *
                        conicP)
                    .clamp(0.0, 1.0),
              )
              ..strokeWidth = 0.85
              ..style = PaintingStyle.stroke,
            dash: 1.5,
            gap: 4.5,
            phase: reducedMotion ? 0.0 : ((now / 1000.0) * 14.0) % 6.0,
          );
        }

        // Apollo Figure-8 Free-Return Trajectory (co-rotating with Moon's synodic frame)
        final outCount =
            math.max(2, (cis.freeReturnOutbound.length * conicP).round());
        final inCount =
            math.max(2, (cis.freeReturnInbound.length * conicP).round());

        _drawDashedPolyline(
          canvas,
          [
            for (var i = 0; i < inCount; i++)
              projCis(
                cis.freeReturnInbound[i].dx,
                cis.freeReturnInbound[i].dy,
              ),
          ],
          Paint()
            ..color = orbitalTone.withValues(
              alpha: (isDark ? 0.20 : 0.28) * conicP,
            )
            ..strokeWidth = 1.0
            ..strokeCap = StrokeCap.round
            ..style = PaintingStyle.stroke,
          dash: 2.0,
          gap: 7.5,
        );
        _drawDashedPolyline(
          canvas,
          [
            for (var i = 0; i < outCount; i++)
              projCis(
                cis.freeReturnOutbound[i].dx,
                cis.freeReturnOutbound[i].dy,
              ),
          ],
          Paint()
            ..color = orbitalTone.withValues(
              alpha: (isDark ? 0.46 : 0.58) * conicP,
            )
            ..strokeWidth = 1.4
            ..strokeCap = StrokeCap.round
            ..style = PaintingStyle.stroke,
          dash: 5.0,
          gap: 6.0,
          phase: reducedMotion ? 0.0 : ((now / 1000.0) * 6.5) % 11.0,
        );
      }

      drawHeroCalmScrim();

      if (nodesP > 0.02) {
        final moonR = 5.4 * nodesP;
        canvas.drawCircle(moon3D, moonR, Paint()..color = bgBase);
        canvas.drawCircle(
          moon3D,
          moonR,
          Paint()
            ..color = orbitalTone.withValues(
              alpha: (isDark ? 0.84 : 0.90) * nodesP,
            )
            ..strokeWidth = 1.25
            ..style = PaintingStyle.stroke,
        );
        final litStart = lunarPhase01 <= 0.5 ? -math.pi / 2.0 : math.pi / 2.0;
        canvas.drawArc(
          Rect.fromCircle(center: moon3D, radius: math.max(0.5, moonR - 1.2)),
          litStart,
          math.pi,
          true,
          Paint()
            ..color = orbitalTone.withValues(
              alpha: (isDark ? 0.42 : 0.52) * nodesP,
            ),
        );

        drawDiamond(l13D, 4.0 * nodesP, (isDark ? 0.66 : 0.78) * nodesP);

        final burnStroke = Paint()
          ..color = orbitalTone.withValues(alpha: (isDark ? 0.72 : 0.84) * nodesP)
          ..strokeWidth = 1.15
          ..style = PaintingStyle.stroke;
        canvas.drawCircle(tli3D, 3.2 * nodesP, Paint()..color = bgBase);
        canvas.drawCircle(tli3D, 3.2 * nodesP, burnStroke);
        canvas.drawCircle(peri3D, 3.2 * nodesP, Paint()..color = bgBase);
        canvas.drawCircle(peri3D, 3.2 * nodesP, burnStroke);

        if (richMix > 0.01) {
          drawDiamond(
            l23D,
            4.2 * nodesP * richMix,
            (isDark ? 0.72 : 0.84) * nodesP * richMix,
            primaryTone,
          );
          drawDiamond(
            l33D,
            3.4 * nodesP * richMix,
            (isDark ? 0.50 : 0.62) * nodesP * richMix,
          );
          drawDiamond(
            l43D,
            4.3 * nodesP * richMix,
            (isDark ? 0.66 : 0.78) * nodesP * richMix,
          );
          drawDiamond(
            l53D,
            4.3 * nodesP * richMix,
            (isDark ? 0.66 : 0.78) * nodesP * richMix,
          );

          final gwPt = cisLive.gatewayPos3D;
          final gw3D = projOrb(gwPt.x, gwPt.y, gwPt.z);
          canvas.drawCircle(
            gw3D,
            2.5 * nodesP,
            Paint()
              ..color = primaryTone.withValues(
                alpha: (isDark ? 0.92 : 0.96) * richMix * nodesP,
              ),
          );
          canvas.drawCircle(
            gw3D,
            5.5 * nodesP,
            Paint()
              ..color = primaryTone.withValues(
                alpha: (isDark ? 0.42 : 0.52) * richMix * nodesP,
              )
              ..strokeWidth = 0.9
              ..style = PaintingStyle.stroke,
          );

          if (richMix > 0.4) {
            final zSign = gwPt.z >= 0 ? '+' : '';
            targets.addAll([
              _TelemetryTarget(
                id: 'gateway',
                position: gw3D,
                title: 'GATEWAY / 9:2 NRHO',
                subtitle: 'T=6.56D / Z=$zSign${(gwPt.z * 550.0).round()} KM',
                isPrimary: true,
              ),
              _TelemetryTarget(
                id: 'em_l2',
                position: l23D,
                title: 'EM-L2 / QUEQIAO RELAY',
                subtitle: '1.156 LD / FAR-SIDE LINK / OWLT 1.48S',
              ),
              _TelemetryTarget(
                id: 'em_l3',
                position: l33D,
                title: 'EM-L3 / ANTIPODAL',
                subtitle: '1.005 LD / OPPOSITE MOON / CR3BP SADDLE',
              ),
              _TelemetryTarget(
                id: 'em_l4',
                position: l43D,
                title: 'EM-L4 / TROJAN',
                subtitle: 'ANG +60.0 DEG / 1.000 LD / 384,400 KM',
              ),
              _TelemetryTarget(
                id: 'em_l5',
                position: l53D,
                title: 'EM-L5 / TROJAN',
                subtitle: 'ANG -60.0 DEG / 1.000 LD / 384,400 KM',
              ),
            ]);
          }
        }
      }

      final illumPct =
          (((1.0 - math.cos(lunarPhase01 * math.pi * 2.0)) / 2.0) * 100.0)
              .round();
      targets.addAll([
        _TelemetryTarget(
          id: 'moon',
          position: moon3D,
          title: 'LUNA / 1.000 LD',
          subtitle: 'T=27.32D / ILLUM $illumPct% / OWLT 1.28S',
        ),
        _TelemetryTarget(
          id: 'em_l1',
          position: l13D,
          title: 'EM-L1 / CISLUNAR NECK',
          subtitle: '0.849 LD / 326,400 KM / CR3BP SADDLE',
        ),
        _TelemetryTarget(
          id: 'tli',
          position: tli3D,
          title: 'TLI / EARTH DEPART',
          subtitle: 'ALT 185 KM / V=10.85 KM/S / DV +3.15',
        ),
        _TelemetryTarget(
          id: 'perilune',
          position: peri3D,
          title: 'PERILUNE / LOI BURN',
          subtitle: 'ALT 110 KM / V=2.42 KM/S / FREE-RETURN',
        ),
      ]);

      drawPointerVernier(cis.rMoon);

      // Live Artemis/Apollo Figure-8 Probe + Exact Equal-Time (6h) Isochrone Trail
      final cisCraft = cisLive.probe;
      final cis3D = projOrb(cisCraft.position.dx, cisCraft.position.dy);

      if (richMix > 0.01 && nodesP > 0.02) {
        for (var ti = 1; ti <= 12; ti++) {
          final tp = CislunarPlate.evaluateProbeAtDays(
            sim.cislunarSimDays - ti * 0.25,
            moonAngleDeg: cisLive.moonAngleDeg,
          );
          final pt3D = projOrb(tp.position.dx, tp.position.dy);
          canvas.drawCircle(
            pt3D,
            1.45 * (1.0 - ti / 24.0),
            Paint()
              ..color = primaryTone.withValues(
                alpha: (1.0 - ti / 13.0) *
                    (isDark ? 0.52 : 0.62) *
                    richMix *
                    nodesP,
              ),
          );
        }
      }

      final cisVelLen =
          (16.0 + math.min(18.0, cisCraft.speedKmS * 1.8)) * nodesP;
      final cisTip3D = projOrb(
        cisCraft.position.dx + cisCraft.tangent.dx * cisVelLen,
        cisCraft.position.dy + cisCraft.tangent.dy * cisVelLen,
      );
      drawProbeWithArrow(cis3D, cisTip3D, nodesP);

      targets.add(
        _TelemetryTarget(
          id: 'probe',
          position: cis3D,
          title: 'ARTEMIS / ${cisCraft.phaseLabel}',
          subtitle:
              'T=6.00D / V=${cisCraft.speedKmS.toStringAsFixed(2)} KM/S / R=${cisCraft.distLd.toStringAsFixed(3)} LD',
          isPrimary: true,
        ),
      );
    }

    // 4. Target Lock-On & Flickering Pixel-Mono Telemetry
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

    // 5. Plane 2: Apollo Réseau corner crosses, Rich Sextant Verniers & Ephemeris Stamps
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

      if (richMix > 0.01 && telemetryP > 0.02 && w >= 680) {
        final vernierPaint = Paint()
          ..color = textMuted.withValues(
            alpha: (isDark ? 0.22 : 0.30) * richMix * telemetryP,
          )
          ..strokeWidth = 0.9;
        final topCenter = w * 0.5;
        for (var i = -6; i <= 6; i++) {
          final tx = (topCenter + i * 16.0).roundToDouble() + 0.5;
          final len = i == 0 ? 6.0 : (i % 3 == 0 ? 4.5 : 2.5);
          canvas.drawLine(Offset(tx, 8), Offset(tx, 8 + len), vernierPaint);
        }
        final leftCenter = h * 0.5;
        for (var i = -5; i <= 5; i++) {
          final ty = (leftCenter + i * 16.0).roundToDouble() + 0.5;
          final len = i == 0 ? 6.0 : (i % 2 == 0 ? 4.0 : 2.5);
          canvas.drawLine(Offset(8, ty), Offset(8 + len, ty), vernierPaint);
        }

        final caretPaint = Paint()
          ..color = primaryTone.withValues(
            alpha: (isDark ? 0.65 : 0.78) * richMix * telemetryP,
          );
        final yawCaretX = (topCenter + (yawDeg / 14.5) * 80.0).roundToDouble();
        canvas.drawRect(Rect.fromLTWH(yawCaretX - 1.5, 6, 3, 5), caretPaint);
        final pitchCaretY =
            (leftCenter + ((pitchDeg - 25.0) / 11.5) * 64.0).roundToDouble();
        canvas.drawRect(Rect.fromLTWH(6, pitchCaretY - 1.5, 5, 3), caretPaint);
      }

      if (telemetryP > 0.02 && w >= 680) {
        final bearing = liveBearingDeg;
        final bearingSeg = bearing != null
            ? 'AZ ${bearing.toStringAsFixed(1).padLeft(5, '0')} / '
            : '';
        final sysSpec = curSystem == OrbitalSystemId.earthMars
            ? '10D/S / E=0.208 / R2:R1=1.524 / J2000'
            : '0.35D/S / EM-MU=0.0122 / 1LD=384400KM / J2000';
        _paintMonoText(
          canvas,
          '${bearingSeg}INC ${pitchDeg.toStringAsFixed(1)} / $sysSpec',
          Offset(w - marginX, h - 16),
          textMuted.withValues(alpha: (isDark ? 0.38 : 0.50) * telemetryP),
          fontSize: 8.0,
          alignRight: true,
        );

        if (richMix > 0.01) {
          final extraStamp = curSystem == OrbitalSystemId.cislunar
              ? ' / LUNAR PH ${(lunarPhase01 * 360.0).toStringAsFixed(0).padLeft(3, '0')} DEG'
              : ' / FULL OBSERVATORY';
          _paintMonoText(
            canvas,
            'JD ${jdSim.toStringAsFixed(4)}$extraStamp',
            Offset(marginX, h - 16),
            textMuted.withValues(
              alpha: (isDark ? 0.34 : 0.46) * richMix * telemetryP,
            ),
            fontSize: 8.0,
          );
        }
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
    final dx = end.dx - start.dx;
    final dy = end.dy - start.dy;
    final total = math.sqrt(dx * dx + dy * dy);
    if (total <= 0) return;
    final ux = dx / total;
    final uy = dy / total;
    final period = dash + gap;
    if (period <= 0) return;
    final path = Path();
    var dist = 0.0;
    while (dist < total) {
      final next = math.min(dist + dash, total);
      path.moveTo(start.dx + ux * dist, start.dy + uy * dist);
      path.lineTo(start.dx + ux * next, start.dy + uy * next);
      dist += period;
    }
    final strokePaint = paint.style == PaintingStyle.stroke
        ? paint
        : (Paint()
            ..color = paint.color
            ..strokeWidth = paint.strokeWidth
            ..strokeCap = paint.strokeCap
            ..style = PaintingStyle.stroke);
    canvas.drawPath(path, strokePaint);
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
    final tp = sim.obtainMonoTextPainter(
      text,
      color,
      fontSize: fontSize,
      fontWeight: fontWeight,
    );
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
      oldDelegate.bgBase != bgBase ||
      oldDelegate.devicePixelRatio != devicePixelRatio;
}
