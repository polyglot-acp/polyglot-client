import 'dart:math' as math;
import 'dart:ui';

/// Pure astrodynamics, 3D orbital projection & J2000 celestial cartography math
/// mirrored 1:1 with `polyglot-web/src/core/ui/astrodynamics.ts`.
///
/// - System A (`earth-mars`): Keplerian Hohmann Transfer Earth (1.000 AU) ->
///   Mars (1.5237 AU), Vis-Viva speed, Kepler's 2nd Law, CR3BP L4/L5, 3D
///   inclined reference plane, Venus inner ring & Main Asteroid Belt.
/// - System B (`cislunar`): Earth -> Moon Apollo/Artemis Figure-8 Free-Return
///   trajectory, CR3BP EM-L1..L5, 3D Near-Rectilinear Halo Orbit (NRHO),
///   Distant Retrograde Orbit (DRO) & Roche critical lobes.
/// - Conformal North-Polar Stereographic J2000 star catalog, extended sky
///   catalog, equatorial graticule & Messier deep-sky objects.
enum OrbitalSystemId { earthMars, cislunar }

enum OrbitalComplexity { standard, rich }

final class Point3D {
  const Point3D(this.x, this.y, this.z);

  final double x;
  final double y;
  final double z;
}

final class AstrodynamicsPlate {
  const AstrodynamicsPlate._({
    required this.focus,
    required this.r1,
    required this.r2,
    required this.rVenus,
    required this.semiMajorAxis,
    required this.semiMajorAu,
    required this.semiMinorAxis,
    required this.focalOffset,
    required this.eccentricity,
    required this.semiLatusRectum,
    required this.omegaDeg,
    required this.transferArcPoints,
    required this.returnArcPoints,
    required this.periapsis,
    required this.apoapsis,
    required this.spacecraft,
    required this.lagrangeL4,
    required this.lagrangeL5,
    required this.inclinedRing3D,
    required this.ascendingNode,
    required this.descendingNode,
    required this.asteroidBeltPoints,
    required this.protractorTicks,
    required this.stars,
    required this.asterisms,
    required this.richStars,
    required this.richAsterisms,
    required this.messierObjects,
    required this.graticule,
  });

  static const double viewBoxWidth = 1200.0;
  static const double viewBoxHeight = 720.0;
  static const double earthOrbitalSpeedKmS = 29.7847;
  static const double marsSemiMajorAu = 1.52373;
  static const double venusSemiMajorAu = 0.72333;
  static const double auLightTimeSec = 499.004784;
  static final double earthMarsOmegaRatio =
      math.pow(1.0 / marsSemiMajorAu, 1.5).toDouble();

  static const double earthMoonMu = 0.0121505856;
  static const double earthMoonDistanceKm = 384400.0;
  static const double earthMoonLightTimeSec = 1.2822;

  // Real physical orbital periods (Earth days) strictly from Kepler's 3rd Law & IAU ephemerides
  static const double earthSiderealPeriodDays = 365.25636;
  static final double venusSiderealPeriodDays =
      earthSiderealPeriodDays * math.pow(venusSemiMajorAu, 1.5).toDouble();
  static final double marsSiderealPeriodDays =
      earthSiderealPeriodDays * math.pow(marsSemiMajorAu, 1.5).toDouble();
  static final double hohmannPeriodDays =
      earthSiderealPeriodDays *
      math.pow((1.0 + marsSemiMajorAu) / 2.0, 1.5).toDouble();
  static final double earthMarsSynodicPeriodDays =
      1.0 / (1.0 / earthSiderealPeriodDays - 1.0 / marsSiderealPeriodDays);
  static final double hohmannHalfTransferDays = hohmannPeriodDays * 0.5;
  static const double _nEarthDegDay = 360.0 / earthSiderealPeriodDays;
  static final double _nMarsDegDay = 360.0 / marsSiderealPeriodDays;
  static final double _deltaNDegDay = _nEarthDegDay - _nMarsDegDay;
  static final double marsStayDays =
      (720.0 - 2.0 * _nEarthDegDay * hohmannHalfTransferDays) / _deltaNDegDay;
  static final double earthStayDays =
      (2.0 * _nMarsDegDay * hohmannHalfTransferDays) / _deltaNDegDay;
  static final double earthMarsMissionCycleDays =
      2.0 * hohmannHalfTransferDays + marsStayDays + earthStayDays;

  static const double moonSiderealPeriodDays = 27.321661;
  static const double synodicMonthDays = 29.530588853;
  static const double nrhoPeriodDays = (2.0 * synodicMonthDays) / 9.0;
  static const double nrhoEccentricity = 0.80;
  static const double apolloFreeReturnPeriodDays = 6.0;

  // Single global time-acceleration multiplier per orbital system (zero per-body fudge factors!)
  static const double earthMarsDaysPerRealSec = 10.0; // 864,000x real time
  static const double cislunarDaysPerRealSec = 0.35; // 30,240x real time
  static const double earthMarsInitialSimDays = 166.0;
  static const double cislunarInitialSimDays = 1.45;

  static const Offset _focus = Offset(600.0, 465.0);
  static const double _r1 = 295.0;
  static const double _r2 = 449.5; // r2 / r1 = 1.52373 (Earth -> Mars)
  static const double _omegaDeg = -188.0;
  static const double _spacecraftNuDeg = 134.0;

  static const Offset _pole = Offset(600.0, 152.0);
  static const double _stereoK = 1160.0;
  static const double _alpha0Deg = 196.0;
  static const double _degToRad = math.pi / 180.0;
  static const double _radToDeg = 180.0 / math.pi;

  final Offset focus;
  final double r1;
  final double r2;
  final double rVenus;
  final double semiMajorAxis;
  final double semiMajorAu;
  final double semiMinorAxis;
  final double focalOffset;
  final double eccentricity;
  final double semiLatusRectum;
  final double omegaDeg;
  final List<Offset> transferArcPoints;
  final List<Offset> returnArcPoints;
  final KeplerPoint periapsis;
  final KeplerPoint apoapsis;
  final KeplerPoint spacecraft;
  final Offset lagrangeL4;
  final Offset lagrangeL5;
  final List<Point3D> inclinedRing3D;
  final Point3D ascendingNode;
  final Point3D descendingNode;
  final List<Offset> asteroidBeltPoints;
  final List<ProtractorTick> protractorTicks;
  final List<ProjectedStar> stars;
  final List<AsterismSegment> asterisms;
  final List<ProjectedStar> richStars;
  final List<AsterismSegment> richAsterisms;
  final List<ProjectedDeepSkyObject> messierObjects;
  final SkyGraticule graticule;

  /// Lazily computed immutable singleton plate shared across frames.
  static final AstrodynamicsPlate instance = compute();

  /// Exact Julian Date from UTC epoch milliseconds (J2000.0 = JD 2451545.0).
  static double computeJulianDate([int? utcMs]) {
    final ms = utcMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    return ms / 86400000.0 + 2440587.5;
  }

  /// Synodic lunar phase fraction [0, 1): 0 = New, 0.25 = 1st Qtr, 0.5 = Full.
  static double computeLunarPhaseFraction(double jd) {
    const synodicMonth = 29.530588853;
    const refNewMoonJd = 2451550.09766;
    return ((((jd - refNewMoonJd) % synodicMonth) + synodicMonth) %
            synodicMonth) /
        synodicMonth;
  }

  /// Formats one-way light time (seconds) into compact telemetry text.
  static String formatLightTime(double seconds) {
    if (seconds < 60.0) {
      return '${seconds.toStringAsFixed(2)}S';
    }
    final m = (seconds / 60.0).floor();
    final s = (seconds % 60.0).floor();
    return '${m.toString().padLeft(2, '0')}M ${s.toString().padLeft(2, '0')}S';
  }

  /// Solves Kepler's Equation M = E - e * sin(E) via Newton-Raphson and returns
  /// true anomaly nu in degrees [0, 360).
  static double solveKeplerTrueAnomalyDeg(
    double meanAnomalyDeg,
    double eccentricity,
  ) {
    final mWrapped = (((meanAnomalyDeg % 360.0) + 360.0) % 360.0) * _degToRad;
    var eAnom = mWrapped + eccentricity * math.sin(mWrapped);
    for (var i = 0; i < 6; i++) {
      final f = eAnom - eccentricity * math.sin(eAnom) - mWrapped;
      final fp = 1.0 - eccentricity * math.cos(eAnom);
      eAnom -= f / fp;
    }
    final halfE = eAnom * 0.5;
    final nu =
        2.0 *
        math.atan2(
          math.sqrt(1.0 + eccentricity) * math.sin(halfE),
          math.sqrt(1.0 - eccentricity) * math.cos(halfE),
        );
    return ((nu * _radToDeg) % 360.0 + 360.0) % 360.0;
  }

  static double _smoothstep01(double edge0, double edge1, double x) {
    if (edge1 == edge0) return x >= edge1 ? 1.0 : 0.0;
    final t = ((x - edge0) / (edge1 - edge0)).clamp(0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
  }

  /// Evaluates a real NASA Conjunction-Class Earth <-> Mars round-trip mission
  /// from ONE single physical simulation clock `simDays`:
  /// Outbound (258.86 d) -> Mars Stay (454.30 d) -> Return (258.86 d) -> Earth Park (587.84 d)
  /// Total cycle = 1559.87 d = 2 exact synodic periods -> ZERO missed encounters forever!
  static EarthMarsLiveState evaluateEarthMarsSystemAtDays(double simDays) {
    final plate = instance;
    const nEarth = _nEarthDegDay;
    final nMars = _nMarsDegDay;
    final nVenus = 360.0 / venusSiderealPeriodDays;
    final halfT = hohmannHalfTransferDays;

    final earthAngleDeg = ((_omegaDeg + nEarth * simDays) % 360.0 + 360.0) % 360.0;
    final marsAngleDeg =
        ((_omegaDeg + 180.0 - nMars * (halfT - simDays)) % 360.0 + 360.0) % 360.0;
    final venusAngleDeg =
        ((_omegaDeg - 48.0 + nVenus * simDays) % 360.0 + 360.0) % 360.0;

    final eRad = earthAngleDeg * _degToRad;
    final mRad = marsAngleDeg * _degToRad;
    final vRad = venusAngleDeg * _degToRad;
    final l4Rad = (marsAngleDeg - 60.0) * _degToRad;
    final l5Rad = (marsAngleDeg + 60.0) * _degToRad;

    final earthRel = Offset(_r1 * math.cos(eRad), _r1 * math.sin(eRad));
    final marsRel = Offset(_r2 * math.cos(mRad), _r2 * math.sin(mRad));
    final venusRel =
        Offset(plate.rVenus * math.cos(vRad), plate.rVenus * math.sin(vRad));
    final l4Rel = Offset(_r2 * math.cos(l4Rad), _r2 * math.sin(l4Rad));
    final l5Rel = Offset(_r2 * math.cos(l5Rad), _r2 * math.sin(l5Rad));
    final phaseDiffDeg = (((marsAngleDeg - earthAngleDeg) % 360.0) + 360.0) % 360.0;

    final cycle = earthMarsMissionCycleDays;
    final missionCycleIndex = (simDays / cycle).floor();
    final tCycleStart = missionCycleIndex * cycle;
    final tau = simDays - tCycleStart;

    final tMarsArrive = halfT;
    final tReturnDepart = halfT + marsStayDays;
    final tEarthArrive = tReturnDepart + halfT;

    final outboundOmegaDeg = _omegaDeg + nEarth * tCycleStart;
    final marsAtReturnDeg =
        _omegaDeg + 180.0 - nMars * (halfT - (tCycleStart + tReturnDepart));
    final returnOmegaDeg = marsAtReturnDeg - 180.0;
    final nextOutboundOmegaDeg = _omegaDeg + nEarth * (tCycleStart + cycle);

    const ellipseFadeOutDays = 24.0;
    const ellipseFadeInDays = 24.0;
    const preBurnRampDays = 18.0;
    const previewOpacity = 0.58;

    late final EarthMarsMissionPhase missionPhase;
    late final bool isTransferActive;
    late final double phaseRemainingDays;
    var transferElapsedDays = 0.0;
    var stayElapsedDays = 0.0;
    late final double activeOmegaDeg;
    late final double ellipseOpacity;
    late final bool highlightOutbound;
    var probeVisibility = 0.0;
    var velocityVectorScale = 0.0;
    var trailFadeOpacity = 0.0;
    late final double probeNuDeg;
    late final Offset probeRel;
    late final Offset probeTangent;
    late final double probeRAu;
    late final double probeSpeedKmS;

    if (tau < tMarsArrive) {
      missionPhase = EarthMarsMissionPhase.outbound;
      isTransferActive = true;
      transferElapsedDays = tau;
      phaseRemainingDays = tMarsArrive - tau;
      activeOmegaDeg = outboundOmegaDeg;
      ellipseOpacity = 1.0;
      highlightOutbound = true;
      probeVisibility = math.min(
        _smoothstep01(0.0, 14.0, transferElapsedDays),
        _smoothstep01(0.0, 12.0, phaseRemainingDays),
      );
      velocityVectorScale = math.min(
        _smoothstep01(2.0, 20.0, transferElapsedDays),
        _smoothstep01(0.0, 18.0, phaseRemainingDays),
      );
      trailFadeOpacity = _smoothstep01(0.0, 14.0, transferElapsedDays);
      probeNuDeg = solveKeplerTrueAnomalyDeg(
        (180.0 * tau) / halfT,
        plate.eccentricity,
      );
      final kp = evaluateKeplerPoint(
        focus: Offset.zero,
        semiLatusRectum: plate.semiLatusRectum,
        eccentricity: plate.eccentricity,
        omegaDeg: activeOmegaDeg,
        nuDeg: probeNuDeg,
      );
      probeRel = kp.position;
      probeTangent = kp.tangent;
      probeRAu = kp.rAu;
      probeSpeedKmS = kp.speedKmS;
    } else if (tau < tReturnDepart) {
      missionPhase = EarthMarsMissionPhase.marsStay;
      isTransferActive = false;
      stayElapsedDays = tau - tMarsArrive;
      phaseRemainingDays = tReturnDepart - tau;
      if (stayElapsedDays < ellipseFadeOutDays) {
        activeOmegaDeg = outboundOmegaDeg;
        highlightOutbound = true;
        ellipseOpacity = 1.0 - _smoothstep01(0.0, ellipseFadeOutDays, stayElapsedDays);
      } else {
        activeOmegaDeg = returnOmegaDeg;
        highlightOutbound = false;
        final fadeIn =
            previewOpacity *
            _smoothstep01(
              ellipseFadeOutDays,
              ellipseFadeOutDays + ellipseFadeInDays,
              stayElapsedDays,
            );
        final preBurn =
            (1.0 - previewOpacity) *
            (1.0 - _smoothstep01(0.0, preBurnRampDays, phaseRemainingDays));
        ellipseOpacity = fadeIn + preBurn;
      }
      trailFadeOpacity =
          1.0 - _smoothstep01(0.0, ellipseFadeOutDays, stayElapsedDays);
      probeNuDeg = 180.0;
      probeRel = marsRel;
      probeTangent = Offset(-math.sin(mRad), math.cos(mRad));
      probeRAu = marsSemiMajorAu;
      probeSpeedKmS = earthOrbitalSpeedKmS / math.sqrt(marsSemiMajorAu);
    } else if (tau < tEarthArrive) {
      missionPhase = EarthMarsMissionPhase.returnLeg;
      isTransferActive = true;
      transferElapsedDays = tau - tReturnDepart;
      phaseRemainingDays = tEarthArrive - tau;
      activeOmegaDeg = returnOmegaDeg;
      ellipseOpacity = 1.0;
      highlightOutbound = false;
      probeVisibility = math.min(
        _smoothstep01(0.0, 14.0, transferElapsedDays),
        _smoothstep01(0.0, 12.0, phaseRemainingDays),
      );
      velocityVectorScale = math.min(
        _smoothstep01(2.0, 20.0, transferElapsedDays),
        _smoothstep01(0.0, 18.0, phaseRemainingDays),
      );
      trailFadeOpacity = _smoothstep01(0.0, 14.0, transferElapsedDays);
      probeNuDeg = solveKeplerTrueAnomalyDeg(
        180.0 + (180.0 * transferElapsedDays) / halfT,
        plate.eccentricity,
      );
      final kp = evaluateKeplerPoint(
        focus: Offset.zero,
        semiLatusRectum: plate.semiLatusRectum,
        eccentricity: plate.eccentricity,
        omegaDeg: activeOmegaDeg,
        nuDeg: probeNuDeg,
      );
      probeRel = kp.position;
      probeTangent = kp.tangent;
      probeRAu = kp.rAu;
      probeSpeedKmS = kp.speedKmS;
    } else {
      missionPhase = EarthMarsMissionPhase.earthPark;
      isTransferActive = false;
      stayElapsedDays = tau - tEarthArrive;
      phaseRemainingDays = cycle - tau;
      if (stayElapsedDays < ellipseFadeOutDays) {
        activeOmegaDeg = returnOmegaDeg;
        highlightOutbound = false;
        ellipseOpacity = 1.0 - _smoothstep01(0.0, ellipseFadeOutDays, stayElapsedDays);
      } else {
        activeOmegaDeg = nextOutboundOmegaDeg;
        highlightOutbound = true;
        final fadeIn =
            previewOpacity *
            _smoothstep01(
              ellipseFadeOutDays,
              ellipseFadeOutDays + ellipseFadeInDays,
              stayElapsedDays,
            );
        final preBurn =
            (1.0 - previewOpacity) *
            (1.0 - _smoothstep01(0.0, preBurnRampDays, phaseRemainingDays));
        ellipseOpacity = fadeIn + preBurn;
      }
      trailFadeOpacity =
          1.0 - _smoothstep01(0.0, ellipseFadeOutDays, stayElapsedDays);
      probeNuDeg = 0.0;
      probeRel = earthRel;
      probeTangent = Offset(-math.sin(eRad), math.cos(eRad));
      probeRAu = 1.0;
      probeSpeedKmS = earthOrbitalSpeedKmS;
    }

    final marsPark = math.min(
      _smoothstep01(tMarsArrive - 8.0, tMarsArrive + 8.0, tau),
      1.0 - _smoothstep01(tReturnDepart - 4.0, tReturnDepart + 12.0, tau),
    );
    final dtFromZero = tau <= cycle * 0.5 ? tau : tau - cycle;
    final earthIn = tau <= cycle * 0.5
        ? 1.0
        : _smoothstep01(tEarthArrive - 8.0, tEarthArrive + 8.0, tau);
    final earthOut = 1.0 - _smoothstep01(-4.0, 12.0, dtFromZero);
    final earthPark = math.min(earthIn, earthOut);

    final parkingRingOpacity = marsPark >= earthPark ? marsPark : earthPark;
    final parkingCenterRel = marsPark >= earthPark ? marsRel : earthRel;
    final parkingRingRadiusScale = 1.0 + 0.35 * (1.0 - parkingRingOpacity);

    final normalizedOmega = ((activeOmegaDeg % 360.0) + 360.0) % 360.0;
    final deltaOmegaRad = (activeOmegaDeg - _omegaDeg) * _degToRad;
    final omRad = activeOmegaDeg * _degToRad;
    final periapsisRel = Offset(_r1 * math.cos(omRad), _r1 * math.sin(omRad));
    final apoapsisRel = Offset(-_r2 * math.cos(omRad), -_r2 * math.sin(omRad));

    return EarthMarsLiveState(
      simDays: simDays,
      missionPhase: missionPhase,
      missionCycleIndex: missionCycleIndex,
      isTransferActive: isTransferActive,
      phaseRemainingDays: phaseRemainingDays,
      transferElapsedDays: transferElapsedDays,
      stayElapsedDays: stayElapsedDays,
      activeOmegaDeg: normalizedOmega,
      deltaOmegaRad: deltaOmegaRad,
      ellipseOpacity: ellipseOpacity,
      highlightOutbound: highlightOutbound,
      probeVisibility: probeVisibility,
      velocityVectorScale: velocityVectorScale,
      parkingRingOpacity: parkingRingOpacity,
      parkingRingRadiusScale: parkingRingRadiusScale,
      parkingCenterRel: parkingCenterRel,
      trailFadeOpacity: trailFadeOpacity,
      venusAngleDeg: venusAngleDeg,
      earthAngleDeg: earthAngleDeg,
      marsAngleDeg: marsAngleDeg,
      probeNuDeg: probeNuDeg,
      probeRel: probeRel,
      probeTangent: probeTangent,
      probeRAu: probeRAu,
      probeSpeedKmS: probeSpeedKmS,
      periapsisRel: periapsisRel,
      apoapsisRel: apoapsisRel,
      venusRel: venusRel,
      earthRel: earthRel,
      marsRel: marsRel,
      l4Rel: l4Rel,
      l5Rel: l5Rel,
      phaseDiffDeg: phaseDiffDeg,
    );
  }

  /// Exact Vis-Viva orbital velocity in km/s for a heliocentric transfer orbit.
  static double visVivaSpeedKmS(double rAu, double aAu) {
    final term = math.max(0.01, (2.0 / rAu) - (1.0 / aAu));
    return earthOrbitalSpeedKmS * math.sqrt(term);
  }

  /// Evaluates exact Keplerian polar position, analytical tangent velocity
  /// vector, heliocentric distance in AU, and Vis-Viva speed in km/s.
  static KeplerPoint evaluateKeplerPoint({
    required Offset focus,
    required double semiLatusRectum,
    required double eccentricity,
    required double omegaDeg,
    required double nuDeg,
    double r1Ref = _r1,
  }) {
    final nu = nuDeg * _degToRad;
    final omega = omegaDeg * _degToRad;
    final denom = 1.0 + eccentricity * math.cos(nu);
    final r = semiLatusRectum / denom;
    final theta = omega + nu;

    final drdnu =
        (semiLatusRectum * eccentricity * math.sin(nu)) / (denom * denom);
    final dx = drdnu * math.cos(theta) - r * math.sin(theta);
    final dy = drdnu * math.sin(theta) + r * math.cos(theta);
    final mag = math.sqrt(dx * dx + dy * dy);
    final safeMag = mag == 0 ? 1.0 : mag;

    final rAu = r / r1Ref;
    final aAu = (semiLatusRectum / (1.0 - eccentricity * eccentricity)) / r1Ref;

    return KeplerPoint(
      position: Offset(
        focus.dx + r * math.cos(theta),
        focus.dy + r * math.sin(theta),
      ),
      tangent: Offset(dx / safeMag, dy / safeMag),
      nuDeg: nuDeg,
      radius: r,
      rAu: rAu,
      speedKmS: visVivaSpeedKmS(rAu, aAu),
    );
  }

  /// Projects a 3D point relative to primary focus F1 through a real 3D
  /// rotation (yaw around Y, inclination pitch around X) and weak perspective.
  static Projected3DPoint projectOrbital3D({
    required double x,
    required double y,
    double z = 0.0,
    required OrbitalCamera camera,
  }) {
    final cy = math.cos(camera.yawRad);
    final sy = math.sin(camera.yawRad);
    final cp = math.cos(camera.pitchRad);
    final sp = math.sin(camera.pitchRad);

    final x1 = x * cy + z * sy;
    final y1 = y;
    final z1 = -x * sy + z * cy;

    final x2 = x1;
    final y2 = y1 * cp - z1 * sp;
    final z2 = y1 * sp + z1 * cp;

    final denom = math.max(240.0, camera.focalLength - z2);
    final scale = camera.focalLength / denom;

    return Projected3DPoint(
      position: Offset(
        camera.origin.dx + x2 * scale,
        camera.origin.dy + y2 * scale,
      ),
      z: z2,
      scale: scale,
    );
  }

  /// Exact ray-plane intersection from a screen pointer into the tilted z=0
  /// orbital plane, returning orbital coordinates and polar azimuth.
  static OrbitalPlaneHit? unprojectPointerToOrbitalPlane({
    required Offset screenPoint,
    required OrbitalCamera camera,
  }) {
    final cy = math.cos(camera.yawRad);
    final sy = math.sin(camera.yawRad);
    final cp = math.cos(camera.pitchRad);
    final sp = math.sin(camera.pitchRad);

    final nx = sy;
    final ny = -cy * sp;
    final nz = cy * cp;

    final u = screenPoint.dx - camera.origin.dx;
    final v = screenPoint.dy - camera.origin.dy;
    final d = camera.focalLength;

    final denom = d * nz - u * nx - v * ny;
    if (denom.abs() < 1e-4) return null;

    final t = (d * nz) / denom;
    if (t <= 0.05 || t > 12.0) return null;

    final x2 = t * u;
    final y2 = t * v;
    final z2 = d * (1.0 - t);

    final x1 = x2;
    final y1 = y2 * cp + z2 * sp;
    final z1 = -y2 * sp + z2 * cp;

    final ox = x1 * cy - z1 * sy;
    final oy = y1;

    final azimuthRad = math.atan2(oy, ox);
    final azimuthDeg = ((azimuthRad * _radToDeg) % 360.0 + 360.0) % 360.0;
    return OrbitalPlaneHit(
      orbitalPosition: Offset(ox, oy),
      azimuthRad: azimuthRad,
      azimuthDeg: azimuthDeg,
      radius: math.sqrt(ox * ox + oy * oy),
    );
  }

  static const String _scrambleGlyphs = '0123456789ABCDEF+-/:=*';

  /// Deterministic Apollo DSKY-style character decode scramble for telemetry.
  static String decodeTelemetryText(
    String target,
    double progress01,
    int frameSeed,
  ) {
    if (progress01 >= 1.0) return target;
    final clamped = progress01.clamp(0.0, 1.0);
    final lockedCount = (target.length * clamped).floor();
    final frontier = math.min(target.length, lockedCount + 5);
    final buf = StringBuffer(target.substring(0, lockedCount));
    for (var i = lockedCount; i < frontier; i++) {
      final ch = target[i];
      if (ch == ' ' || ch == '/') {
        buf.write(ch);
      } else {
        final idx =
            ((frameSeed * 1.7 + i * 7.3).floor().abs()) % _scrambleGlyphs.length;
        buf.write(_scrambleGlyphs[idx]);
      }
    }
    return buf.toString();
  }

  static String _formatRa(double raDeg) {
    final totalHours = (((raDeg % 360.0) + 360.0) % 360.0) / 15.0;
    final h = totalHours.floor();
    final m = ((totalHours - h) * 60.0).floor();
    return '${h.toString().padLeft(2, '0')}H${m.toString().padLeft(2, '0')}M';
  }

  static String _formatDec(double decDeg) {
    final sign = decDeg >= 0 ? '+' : '-';
    final abs = decDeg.abs();
    final d = abs.floor();
    final m = ((abs - d) * 60.0).floor();
    return '$sign${d.toString().padLeft(2, '0')}D${m.toString().padLeft(2, '0')}M';
  }

  static ProjectedStar? _projectRawStar(_RawStar raw, int idx) {
    final stereoR =
        _stereoK * math.tan(((90.0 - raw.decDeg) / 2.0) * _degToRad);
    final theta = (raw.raDeg - _alpha0Deg) * _degToRad;
    final x = _pole.dx + stereoR * math.cos(theta);
    final y = _pole.dy - stereoR * math.sin(theta);
    if (x < 20 || x > viewBoxWidth - 20 || y < 18 || y > viewBoxHeight - 18) {
      return null;
    }
    final radius = (1.62 - raw.mag * 0.22).clamp(0.72, 1.75);
    final opacity = (0.68 - raw.mag * 0.095).clamp(0.24, 0.74);
    return ProjectedStar(
      id: raw.id,
      name: raw.name,
      designation: raw.designation,
      catalogTag: raw.catalogTag,
      raText: _formatRa(raw.raDeg),
      decText: _formatDec(raw.decDeg),
      mag: raw.mag,
      position: Offset(x, y),
      radius: radius,
      opacity: opacity,
      warm: raw.warm,
      twinkleDelay: (idx * 0.73) % 4.6,
      twinkleDur: 4.8 + ((idx * 1.17) % 2.8),
    );
  }

  static AstrodynamicsPlate compute() {
    const a = (_r1 + _r2) / 2.0;
    const c = (_r2 - _r1) / 2.0;
    const e = c / a;
    final b = math.sqrt(_r1 * _r2);
    final p = a * (1.0 - e * e);
    const rVenus = _r1 * venusSemiMajorAu;

    final transferArc = <Offset>[
      for (var nu = 0; nu <= 180; nu += 1)
        evaluateKeplerPoint(
          focus: _focus,
          semiLatusRectum: p,
          eccentricity: e,
          omegaDeg: _omegaDeg,
          nuDeg: nu.toDouble(),
        ).position,
    ];

    final returnArc = <Offset>[
      for (var nu = 180; nu <= 360; nu += 2)
        evaluateKeplerPoint(
          focus: _focus,
          semiLatusRectum: p,
          eccentricity: e,
          omegaDeg: _omegaDeg,
          nuDeg: nu.toDouble(),
        ).position,
    ];

    final periapsis = evaluateKeplerPoint(
      focus: _focus,
      semiLatusRectum: p,
      eccentricity: e,
      omegaDeg: _omegaDeg,
      nuDeg: 0,
    );
    final apoapsis = evaluateKeplerPoint(
      focus: _focus,
      semiLatusRectum: p,
      eccentricity: e,
      omegaDeg: _omegaDeg,
      nuDeg: 180,
    );
    final spacecraft = evaluateKeplerPoint(
      focus: _focus,
      semiLatusRectum: p,
      eccentricity: e,
      omegaDeg: _omegaDeg,
      nuDeg: _spacecraftNuDeg,
    );

    const l4Theta = (_omegaDeg + 180.0 - 60.0) * _degToRad;
    final lagrangeL4 = Offset(
      _focus.dx + _r2 * math.cos(l4Theta),
      _focus.dy + _r2 * math.sin(l4Theta),
    );

    const l5Theta = (_omegaDeg + 180.0 + 60.0) * _degToRad;
    final lagrangeL5 = Offset(
      _focus.dx + _r2 * math.cos(l5Theta),
      _focus.dy + _r2 * math.sin(l5Theta),
    );

    // 7.5 deg inclined 3D reference ring around Line of Nodes (32 deg)
    const nodeRad = 32.0 * _degToRad;
    const incRad = 7.5 * _degToRad;
    final cosNode = math.cos(nodeRad);
    final sinNode = math.sin(nodeRad);
    final cosInc = math.cos(incRad);
    final sinInc = math.sin(incRad);
    final inclinedRing3D = <Point3D>[];
    for (var deg = 0; deg <= 360; deg += 3) {
      final u = deg * _degToRad;
      final lx = _r2 * math.cos(u);
      final ly = _r2 * math.sin(u);
      final ty = ly * cosInc;
      final tz = ly * sinInc;
      inclinedRing3D.add(
        Point3D(lx * cosNode - ty * sinNode, lx * sinNode + ty * cosNode, tz),
      );
    }
    final ascendingNode = Point3D(_r2 * cosNode, _r2 * sinNode, 0.0);
    final descendingNode = Point3D(-_r2 * cosNode, -_r2 * sinNode, 0.0);

    // Deterministic Main Asteroid Belt dust stipples (2.12..2.64 AU)
    final asteroidBeltPoints = <Offset>[];
    for (var i = 0; i < 120; i++) {
      final h1 = (math.sin(i * 12.9898 + 78.233) * 43758.5453).abs() % 1.0;
      final h2 = (math.sin(i * 39.3467 + 11.135) * 24634.6345).abs() % 1.0;
      final ang = (i / 120.0) * math.pi * 2.0 + (h1 - 0.5) * 0.09;
      final rad = _r1 * (2.12 + h2 * 0.52);
      asteroidBeltPoints.add(Offset(rad * math.cos(ang), rad * math.sin(ang)));
    }

    final ticks = <ProtractorTick>[];
    for (var deg = 0; deg < 360; deg += 5) {
      final rad = deg * _degToRad;
      final cos = math.cos(rad);
      final sin = math.sin(rad);
      final isMajor = deg % 30 == 0;
      final isMedium = !isMajor && deg % 15 == 0;
      final len = isMajor ? 9.5 : (isMedium ? 5.5 : 3.0);
      final tier = isMajor
          ? ProtractorTickTier.major
          : (isMedium ? ProtractorTickTier.medium : ProtractorTickTier.minor);
      ticks.add(
        ProtractorTick(
          start: Offset(_focus.dx + _r2 * cos, _focus.dy + _r2 * sin),
          end: Offset(
            _focus.dx + (_r2 + len) * cos,
            _focus.dy + (_r2 + len) * sin,
          ),
          tier: tier,
          angleDeg: deg,
        ),
      );
    }

    final starMap = <String, ProjectedStar>{};
    final stars = <ProjectedStar>[];
    for (var i = 0; i < _j2000Stars.length; i++) {
      final star = _projectRawStar(_j2000Stars[i], i);
      if (star == null) continue;
      stars.add(star);
      starMap[star.id] = star;
    }

    final asterisms = <AsterismSegment>[];
    for (final chain in _asterismChains) {
      for (var i = 0; i < chain.length - 1; i++) {
        final aStar = starMap[chain[i]];
        final bStar = starMap[chain[i + 1]];
        if (aStar != null && bStar != null) {
          asterisms.add(AsterismSegment(aStar.position, bStar.position));
        }
      }
    }

    final richStars = <ProjectedStar>[];
    for (var i = 0; i < _j2000RichStars.length; i++) {
      final star = _projectRawStar(_j2000RichStars[i], i + _j2000Stars.length);
      if (star == null) continue;
      richStars.add(star);
      starMap[star.id] = star;
    }

    final richAsterisms = <AsterismSegment>[];
    for (final chain in _richAsterismChains) {
      for (var i = 0; i < chain.length - 1; i++) {
        final aStar = starMap[chain[i]];
        final bStar = starMap[chain[i + 1]];
        if (aStar != null && bStar != null) {
          richAsterisms.add(AsterismSegment(aStar.position, bStar.position));
        }
      }
    }

    final messierObjects = <ProjectedDeepSkyObject>[];
    for (final raw in _j2000MessierObjects) {
      final stereoR =
          _stereoK * math.tan(((90.0 - raw.decDeg) / 2.0) * _degToRad);
      final theta = (raw.raDeg - _alpha0Deg) * _degToRad;
      final x = _pole.dx + stereoR * math.cos(theta);
      final y = _pole.dy - stereoR * math.sin(theta);
      if (x < 24 || x > viewBoxWidth - 24 || y < 22 || y > viewBoxHeight - 22) {
        continue;
      }
      messierObjects.add(
        ProjectedDeepSkyObject(
          id: raw.id,
          catalogId: raw.catalogId,
          name: raw.name,
          kind: raw.kind,
          raText: _formatRa(raw.raDeg),
          decText: _formatDec(raw.decDeg),
          distanceText: raw.distanceText,
          position: Offset(x, y),
          angleDeg: raw.angleDeg,
        ),
      );
    }

    final graticule = SkyGraticule(
      pole: _pole,
      declinationRings: List.unmodifiable([
        for (final decDeg in const [75.0, 60.0, 45.0, 30.0])
          DeclinationRing(
            decDeg: decDeg,
            radius: _stereoK * math.tan(((90.0 - decDeg) / 2.0) * _degToRad),
          ),
      ]),
      raMeridians: List.unmodifiable([
        for (var idx = 0; idx < 12; idx++)
          RaMeridian(
            raHour: idx * 2,
            thetaRad: (idx * 30.0 - _alpha0Deg) * _degToRad,
          ),
      ]),
    );

    return AstrodynamicsPlate._(
      focus: _focus,
      r1: _r1,
      r2: _r2,
      rVenus: rVenus,
      semiMajorAxis: a,
      semiMajorAu: a / _r1,
      semiMinorAxis: b,
      focalOffset: c,
      eccentricity: e,
      semiLatusRectum: p,
      omegaDeg: _omegaDeg,
      transferArcPoints: List.unmodifiable(transferArc),
      returnArcPoints: List.unmodifiable(returnArc),
      periapsis: periapsis,
      apoapsis: apoapsis,
      spacecraft: spacecraft,
      lagrangeL4: lagrangeL4,
      lagrangeL5: lagrangeL5,
      inclinedRing3D: List.unmodifiable(inclinedRing3D),
      ascendingNode: ascendingNode,
      descendingNode: descendingNode,
      asteroidBeltPoints: List.unmodifiable(asteroidBeltPoints),
      protractorTicks: List.unmodifiable(ticks),
      stars: List.unmodifiable(stars),
      asterisms: List.unmodifiable(asterisms),
      richStars: List.unmodifiable(richStars),
      richAsterisms: List.unmodifiable(richAsterisms),
      messierObjects: List.unmodifiable(messierObjects),
      graticule: graticule,
    );
  }
}

// ============================================================================
// Cislunar (Earth -> Moon Apollo / Artemis) Plate
// ============================================================================

final class CislunarProbeState {
  const CislunarProbeState({
    required this.position,
    required this.tangent,
    required this.distLd,
    required this.moonDistLd,
    required this.speedKmS,
    required this.phase01,
    required this.phaseLabel,
  });

  final Offset position;
  final Offset tangent;
  final double distLd;
  final double moonDistLd;
  final double speedKmS;
  final double phase01;
  final String phaseLabel;
}

final class CislunarPlate {
  const CislunarPlate._({
    required this.focus,
    required this.rLeo,
    required this.rMoon,
    required this.moonAngleDeg,
    required this.moonRel,
    required this.l1,
    required this.l2,
    required this.l3,
    required this.l4,
    required this.l5,
    required this.freeReturnOutbound,
    required this.freeReturnInbound,
    required this.tliPoint,
    required this.perilunePoint,
    required this.nrhoPoints3D,
    required this.droPoints,
    required this.rocheEarthLobe,
    required this.rocheMoonLobe,
    required this.protractorTicks,
  });

  static const double _degToRad = math.pi / 180.0;
  static const double _rLeo = 83.0; // 0.20 * _rMoon -> exact tangency with Figure-8 TLI perigee
  static const double _rMoon = 415.0; // 1.000 LD = 384,400 km
  static const double _moonAngleDeg = -12.0;

  static const double _emL1Frac = 0.8491;
  static const double _emL2Frac = 1.1557;
  static const double _emL3Frac = -1.0051;

  static const List<(double, double)> _freeReturnWaypointsLd = [
    (-0.20, 0.00),
    (0.02, 0.21),
    (0.36, 0.22),
    (0.66, 0.11),
    (0.83, 0.00),
    (0.99, -0.11),
    (1.11, 0.00),
    (0.99, 0.11),
    (0.83, 0.00),
    (0.66, -0.11),
    (0.36, -0.22),
    (0.02, -0.21),
  ];

  final Offset focus;
  final double rLeo;
  final double rMoon;
  final double moonAngleDeg;
  final Offset moonRel;
  final Offset l1;
  final Offset l2;
  final Offset l3;
  final Offset l4;
  final Offset l5;
  final List<Offset> freeReturnOutbound;
  final List<Offset> freeReturnInbound;
  final Offset tliPoint;
  final Offset perilunePoint;
  final List<Point3D> nrhoPoints3D;
  final List<Offset> droPoints;
  final List<Offset> rocheEarthLobe;
  final List<Offset> rocheMoonLobe;
  final List<ProtractorTick> protractorTicks;

  static final CislunarPlate instance = compute();

  static const int _cdfSamples = 240;
  static final List<double> _freeReturnTimeCdf = _buildFreeReturnTimeCdf();

  static List<double> _buildFreeReturnTimeCdf() {
    final cdf = List<double>.filled(_cdfSamples + 1, 0.0);
    var totalT = 0.0;
    var prev = evaluateProbe(0.0);
    for (var i = 1; i <= _cdfSamples; i++) {
      final s = i / _cdfSamples;
      final cur = evaluateProbe(s);
      final ds = (cur.position - prev.position).distance;
      final vAvg = math.max(0.5, (cur.speedKmS + prev.speedKmS) * 0.5);
      totalT += ds / vAvg;
      cdf[i] = totalT;
      prev = cur;
    }
    final denom = totalT == 0 ? 1.0 : totalT;
    for (var i = 0; i <= _cdfSamples; i++) {
      cdf[i] /= denom;
    }
    return cdf;
  }

  static double _mapTimeFracToSplineParam(double timeFrac01) {
    final target = ((timeFrac01 % 1.0) + 1.0) % 1.0;
    var lo = 0;
    var hi = _cdfSamples;
    while (lo + 1 < hi) {
      final mid = (lo + hi) >> 1;
      if (_freeReturnTimeCdf[mid] <= target) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final t0 = _freeReturnTimeCdf[lo];
    final t1 = _freeReturnTimeCdf[hi];
    final frac = t1 > t0 ? (target - t0) / (t1 - t0) : 0.0;
    return (lo + frac) / _cdfSamples;
  }

  /// Evaluates the Apollo/Artemis probe at physical simulated time `simDays`
  /// (strictly 6.00 d period with exact dt = ds / v(s) pacing), rotated by `moonAngleDeg`.
  static CislunarProbeState evaluateProbeAtDays(
    double simDays, {
    double moonAngleDeg = _moonAngleDeg,
  }) {
    final timeFrac =
        (((simDays / AstrodynamicsPlate.apolloFreeReturnPeriodDays) % 1.0) + 1.0) %
        1.0;
    final splineParam = _mapTimeFracToSplineParam(timeFrac);
    final base = evaluateProbe(splineParam);
    final deltaRad = (moonAngleDeg - _moonAngleDeg) * _degToRad;
    if (deltaRad.abs() < 1e-6) return base;
    final c = math.cos(deltaRad);
    final s = math.sin(deltaRad);
    return CislunarProbeState(
      position: Offset(
        base.position.dx * c - base.position.dy * s,
        base.position.dx * s + base.position.dy * c,
      ),
      tangent: Offset(
        base.tangent.dx * c - base.tangent.dy * s,
        base.tangent.dx * s + base.tangent.dy * c,
      ),
      distLd: base.distLd,
      moonDistLd: base.moonDistLd,
      speedKmS: base.speedKmS,
      phase01: base.phase01,
      phaseLabel: base.phaseLabel,
    );
  }

  /// Evaluates the 3D Artemis Gateway 9:2 NRHO beacon at physical simulated time `simDays`
  /// (strictly 6.56235 d period via Kepler's Equation e = 0.80), rotated by `moonAngleDeg`.
  static ({Point3D pos, double nuDeg}) evaluateNrhoAtDays3D(
    double simDays, {
    double moonAngleDeg = _moonAngleDeg,
  }) {
    final meanAnomalyDeg = (360.0 / AstrodynamicsPlate.nrhoPeriodDays) * simDays;
    final nuDeg = AstrodynamicsPlate.solveKeplerTrueAnomalyDeg(
      meanAnomalyDeg,
      AstrodynamicsPlate.nrhoEccentricity,
    );
    final base = evaluateNrhoPoint3D(nuDeg * _degToRad);
    final deltaRad = (moonAngleDeg - _moonAngleDeg) * _degToRad;
    if (deltaRad.abs() < 1e-6) return (pos: base, nuDeg: nuDeg);
    final c = math.cos(deltaRad);
    final s = math.sin(deltaRad);
    return (
      pos: Point3D(base.x * c - base.y * s, base.x * s + base.y * c, base.z),
      nuDeg: nuDeg,
    );
  }

  /// Evaluates the complete Earth-Moon Cislunar system from ONE single physical clock `simDays`.
  static CislunarLiveState evaluateSystemAtDays(double simDays) {
    final cis = instance;
    final moonAngleDeg =
        ((_moonAngleDeg +
                    (360.0 / AstrodynamicsPlate.moonSiderealPeriodDays) * simDays) %
                360.0 +
            360.0) %
        360.0;
    final deltaAngleRad = (moonAngleDeg - _moonAngleDeg) * _degToRad;
    final c = math.cos(deltaAngleRad);
    final s = math.sin(deltaAngleRad);
    Offset rot(Offset pt) => Offset(pt.dx * c - pt.dy * s, pt.dx * s + pt.dy * c);

    final probe = evaluateProbeAtDays(simDays, moonAngleDeg: moonAngleDeg);
    final gw = evaluateNrhoAtDays3D(simDays, moonAngleDeg: moonAngleDeg);

    return CislunarLiveState(
      simDays: simDays,
      moonAngleDeg: moonAngleDeg,
      deltaAngleRad: deltaAngleRad,
      moonRel: rot(cis.moonRel),
      l1: rot(cis.l1),
      l2: rot(cis.l2),
      l3: rot(cis.l3),
      l4: rot(cis.l4),
      l5: rot(cis.l5),
      tliPoint: rot(cis.tliPoint),
      perilunePoint: rot(cis.perilunePoint),
      probe: probe,
      gatewayPos3D: gw.pos,
      gatewayNuDeg: gw.nuDeg,
    );
  }

  static Offset _rotateLocal2D(double u, double v, double angleRad) {
    final c = math.cos(angleRad);
    final s = math.sin(angleRad);
    return Offset(u * c - v * s, u * s + v * c);
  }

  static ({double u, double v, double du, double dv}) _evalClosedCatmullRom(
    double phase01,
  ) {
    const pts = _freeReturnWaypointsLd;
    final n = pts.length;
    final wrapped = ((phase01 % 1.0) + 1.0) % 1.0;
    final scaled = wrapped * n;
    final seg = scaled.floor() % n;
    final t = scaled - scaled.floor();
    final t2 = t * t;
    final t3 = t2 * t;

    final p0 = pts[(seg - 1 + n) % n];
    final p1 = pts[seg];
    final p2 = pts[(seg + 1) % n];
    final p3 = pts[(seg + 2) % n];

    double interp(double a, double b, double c, double d) =>
        0.5 *
        (2.0 * b +
            (-a + c) * t +
            (2.0 * a - 5.0 * b + 4.0 * c - d) * t2 +
            (-a + 3.0 * b - 3.0 * c + d) * t3);

    double deriv(double a, double b, double c, double d) =>
        0.5 *
        ((-a + c) +
            2.0 * (2.0 * a - 5.0 * b + 4.0 * c - d) * t +
            3.0 * (-a + 3.0 * b - 3.0 * c + d) * t2);

    return (
      u: interp(p0.$1, p1.$1, p2.$1, p3.$1),
      v: interp(p0.$2, p1.$2, p2.$2, p3.$2),
      du: deriv(p0.$1, p1.$1, p2.$1, p3.$1),
      dv: deriv(p0.$2, p1.$2, p2.$2, p3.$2),
    );
  }

  static CislunarProbeState evaluateProbe(double phase01) {
    final wrapped = ((phase01 % 1.0) + 1.0) % 1.0;
    const angleRad = _moonAngleDeg * _degToRad;
    final eval = _evalClosedCatmullRom(wrapped);
    final pos = _rotateLocal2D(eval.u * _rMoon, eval.v * _rMoon, angleRad);
    final c = math.cos(angleRad);
    final s = math.sin(angleRad);
    final rdu = eval.du * c - eval.dv * s;
    final rdv = eval.du * s + eval.dv * c;
    final mag = math.sqrt(rdu * rdu + rdv * rdv);
    final safeMag = mag == 0 ? 1.0 : mag;

    final distLd = math.sqrt(eval.u * eval.u + eval.v * eval.v);
    final moonDistLd =
        math.sqrt((eval.u - 1.0) * (eval.u - 1.0) + eval.v * eval.v);

    final rEPhys = math.max(0.017, distLd - 0.183);
    final rMPhys = math.max(0.0048, moonDistLd - 0.1052);
    final vSq = math.max(
      0.72,
      (2.0 * 1.03694) / rEPhys + (2.0 * 0.012754) / rMPhys - 1.9,
    );
    final speedKmS = math.sqrt(vSq);

    final phaseLabel = (wrapped > 0.38 && wrapped < 0.62)
        ? 'PERILUNE'
        : (wrapped < 0.5 ? 'OUTBOUND' : 'RETURN');

    return CislunarProbeState(
      position: pos,
      tangent: Offset(rdu / safeMag, rdv / safeMag),
      distLd: distLd,
      moonDistLd: moonDistLd,
      speedKmS: speedKmS,
      phase01: wrapped,
      phaseLabel: phaseLabel,
    );
  }

  static Point3D evaluateNrhoPoint3D(double psiRad) {
    const angleRad = _moonAngleDeg * _degToRad;
    final localU = _rMoon + (29.0 - 19.0 * math.cos(psiRad));
    final localV = 36.0 * math.sin(psiRad);
    final localZ = 51.0 - 77.0 * math.cos(psiRad);
    final rot = _rotateLocal2D(localU, localV, angleRad);
    return Point3D(rot.dx, rot.dy, localZ);
  }

  static CislunarPlate compute() {
    const angleRad = _moonAngleDeg * _degToRad;
    final moonRel = _rotateLocal2D(_rMoon, 0.0, angleRad);
    final l1 = _rotateLocal2D(_rMoon * _emL1Frac, 0.0, angleRad);
    final l2 = _rotateLocal2D(_rMoon * _emL2Frac, 0.0, angleRad);
    final l3 = _rotateLocal2D(_rMoon * _emL3Frac, 0.0, angleRad);

    const l4Rad = (_moonAngleDeg - 60.0) * _degToRad;
    const l5Rad = (_moonAngleDeg + 60.0) * _degToRad;
    final l4 = Offset(_rMoon * math.cos(l4Rad), _rMoon * math.sin(l4Rad));
    final l5 = Offset(_rMoon * math.cos(l5Rad), _rMoon * math.sin(l5Rad));

    const halfSteps = 120;
    final freeReturnOutbound = <Offset>[
      for (var i = 0; i <= halfSteps; i++)
        evaluateProbe((i / halfSteps) * 0.5).position,
    ];
    final freeReturnInbound = <Offset>[
      for (var i = 0; i <= halfSteps; i++)
        evaluateProbe(0.5 + (i / halfSteps) * 0.5).position,
    ];

    final tliPoint = evaluateProbe(0.0).position;
    final perilunePoint = evaluateProbe(0.5).position;

    final nrhoPoints3D = <Point3D>[
      for (var deg = 0; deg <= 360; deg += 4)
        evaluateNrhoPoint3D(deg * _degToRad),
    ];

    final droPoints = <Offset>[
      for (var deg = 0; deg <= 360; deg += 4)
        _rotateLocal2D(
          _rMoon + 0.19 * _rMoon * math.cos(deg * _degToRad),
          0.28 * _rMoon * math.sin(deg * _degToRad),
          angleRad,
        ),
    ];

    final rocheEarthLobe = <Offset>[];
    for (var deg = 0; deg <= 360; deg += 5) {
      final t = deg * _degToRad;
      final cosT = math.cos(t);
      final sinT = math.sin(t);
      final uLd = 0.095 + 0.754 * cosT;
      final posCos = math.max(0.0, cosT);
      final pinch = 1.0 - 0.38 * posCos * posCos;
      final vLd = 0.56 * sinT * pinch;
      rocheEarthLobe.add(_rotateLocal2D(uLd * _rMoon, vLd * _rMoon, angleRad));
    }

    final rocheMoonLobe = <Offset>[];
    for (var deg = 0; deg <= 360; deg += 5) {
      final t = deg * _degToRad;
      final cosT = math.cos(t);
      final sinT = math.sin(t);
      final uLd = 0.992 + 0.143 * cosT;
      final negCos = math.max(0.0, -cosT);
      final pinch = 1.0 - 0.34 * negCos * negCos;
      final vLd = 0.118 * sinT * pinch;
      rocheMoonLobe.add(_rotateLocal2D(uLd * _rMoon, vLd * _rMoon, angleRad));
    }

    final ticks = <ProtractorTick>[];
    for (var deg = 0; deg < 360; deg += 5) {
      final rad = deg * _degToRad;
      final cos = math.cos(rad);
      final sin = math.sin(rad);
      final isMajor = deg % 30 == 0;
      final isMedium = !isMajor && deg % 15 == 0;
      final len = isMajor ? 9.5 : (isMedium ? 5.5 : 3.0);
      final tier = isMajor
          ? ProtractorTickTier.major
          : (isMedium ? ProtractorTickTier.medium : ProtractorTickTier.minor);
      ticks.add(
        ProtractorTick(
          start: Offset(_rMoon * cos, _rMoon * sin),
          end: Offset((_rMoon + len) * cos, (_rMoon + len) * sin),
          tier: tier,
          angleDeg: deg,
        ),
      );
    }

    return CislunarPlate._(
      focus: const Offset(600.0, 465.0),
      rLeo: _rLeo,
      rMoon: _rMoon,
      moonAngleDeg: _moonAngleDeg,
      moonRel: moonRel,
      l1: l1,
      l2: l2,
      l3: l3,
      l4: l4,
      l5: l5,
      freeReturnOutbound: List.unmodifiable(freeReturnOutbound),
      freeReturnInbound: List.unmodifiable(freeReturnInbound),
      tliPoint: tliPoint,
      perilunePoint: perilunePoint,
      nrhoPoints3D: List.unmodifiable(nrhoPoints3D),
      droPoints: List.unmodifiable(droPoints),
      rocheEarthLobe: List.unmodifiable(rocheEarthLobe),
      rocheMoonLobe: List.unmodifiable(rocheMoonLobe),
      protractorTicks: List.unmodifiable(ticks),
    );
  }
}

enum EarthMarsMissionPhase { outbound, marsStay, returnLeg, earthPark }

final class EarthMarsLiveState {
  const EarthMarsLiveState({
    required this.simDays,
    required this.missionPhase,
    required this.missionCycleIndex,
    required this.isTransferActive,
    required this.phaseRemainingDays,
    required this.transferElapsedDays,
    required this.stayElapsedDays,
    required this.activeOmegaDeg,
    required this.deltaOmegaRad,
    required this.ellipseOpacity,
    required this.highlightOutbound,
    required this.probeVisibility,
    required this.velocityVectorScale,
    required this.parkingRingOpacity,
    required this.parkingRingRadiusScale,
    required this.parkingCenterRel,
    required this.trailFadeOpacity,
    required this.venusAngleDeg,
    required this.earthAngleDeg,
    required this.marsAngleDeg,
    required this.probeNuDeg,
    required this.probeRel,
    required this.probeTangent,
    required this.probeRAu,
    required this.probeSpeedKmS,
    required this.periapsisRel,
    required this.apoapsisRel,
    required this.venusRel,
    required this.earthRel,
    required this.marsRel,
    required this.l4Rel,
    required this.l5Rel,
    required this.phaseDiffDeg,
  });

  final double simDays;
  final EarthMarsMissionPhase missionPhase;
  final int missionCycleIndex;
  final bool isTransferActive;
  final double phaseRemainingDays;
  final double transferElapsedDays;
  final double stayElapsedDays;
  final double activeOmegaDeg;
  final double deltaOmegaRad;
  final double ellipseOpacity;
  final bool highlightOutbound;
  final double probeVisibility;
  final double velocityVectorScale;
  final double parkingRingOpacity;
  final double parkingRingRadiusScale;
  final Offset parkingCenterRel;
  final double trailFadeOpacity;
  final double venusAngleDeg;
  final double earthAngleDeg;
  final double marsAngleDeg;
  final double probeNuDeg;
  final Offset probeRel;
  final Offset probeTangent;
  final double probeRAu;
  final double probeSpeedKmS;
  final Offset periapsisRel;
  final Offset apoapsisRel;
  final Offset venusRel;
  final Offset earthRel;
  final Offset marsRel;
  final Offset l4Rel;
  final Offset l5Rel;
  final double phaseDiffDeg;
}

final class CislunarLiveState {
  const CislunarLiveState({
    required this.simDays,
    required this.moonAngleDeg,
    required this.deltaAngleRad,
    required this.moonRel,
    required this.l1,
    required this.l2,
    required this.l3,
    required this.l4,
    required this.l5,
    required this.tliPoint,
    required this.perilunePoint,
    required this.probe,
    required this.gatewayPos3D,
    required this.gatewayNuDeg,
  });

  final double simDays;
  final double moonAngleDeg;
  final double deltaAngleRad;
  final Offset moonRel;
  final Offset l1;
  final Offset l2;
  final Offset l3;
  final Offset l4;
  final Offset l5;
  final Offset tliPoint;
  final Offset perilunePoint;
  final CislunarProbeState probe;
  final Point3D gatewayPos3D;
  final double gatewayNuDeg;
}

final class OrbitalCamera {
  const OrbitalCamera({
    required this.pitchRad,
    required this.yawRad,
    required this.focalLength,
    required this.origin,
  });

  final double pitchRad;
  final double yawRad;
  final double focalLength;
  final Offset origin;
}

final class Projected3DPoint {
  const Projected3DPoint({
    required this.position,
    required this.z,
    required this.scale,
  });

  final Offset position;
  final double z;
  final double scale;
}

final class OrbitalPlaneHit {
  const OrbitalPlaneHit({
    required this.orbitalPosition,
    required this.azimuthRad,
    required this.azimuthDeg,
    required this.radius,
  });

  final Offset orbitalPosition;
  final double azimuthRad;
  final double azimuthDeg;
  final double radius;
}

final class KeplerPoint {
  const KeplerPoint({
    required this.position,
    required this.tangent,
    required this.nuDeg,
    required this.radius,
    required this.rAu,
    required this.speedKmS,
  });

  final Offset position;
  final Offset tangent;
  final double nuDeg;
  final double radius;
  final double rAu;
  final double speedKmS;
}

enum ProtractorTickTier { minor, medium, major }

final class ProtractorTick {
  const ProtractorTick({
    required this.start,
    required this.end,
    required this.tier,
    required this.angleDeg,
  });

  final Offset start;
  final Offset end;
  final ProtractorTickTier tier;
  final int angleDeg;
}

final class ProjectedStar {
  const ProjectedStar({
    required this.id,
    required this.name,
    required this.designation,
    required this.catalogTag,
    required this.raText,
    required this.decText,
    required this.mag,
    required this.position,
    required this.radius,
    required this.opacity,
    required this.warm,
    required this.twinkleDelay,
    required this.twinkleDur,
  });

  final String id;
  final String name;
  final String designation;
  final String catalogTag;
  final String raText;
  final String decText;
  final double mag;
  final Offset position;
  final double radius;
  final double opacity;
  final bool warm;
  final double twinkleDelay;
  final double twinkleDur;
}

final class AsterismSegment {
  const AsterismSegment(this.from, this.to);

  final Offset from;
  final Offset to;
}

enum DeepSkyKind { galaxy, cluster, nebula }

final class ProjectedDeepSkyObject {
  const ProjectedDeepSkyObject({
    required this.id,
    required this.catalogId,
    required this.name,
    required this.kind,
    required this.raText,
    required this.decText,
    required this.distanceText,
    required this.position,
    required this.angleDeg,
  });

  final String id;
  final String catalogId;
  final String name;
  final DeepSkyKind kind;
  final String raText;
  final String decText;
  final String distanceText;
  final Offset position;
  final double angleDeg;
}

final class DeclinationRing {
  const DeclinationRing({required this.decDeg, required this.radius});

  final double decDeg;
  final double radius;
}

final class RaMeridian {
  const RaMeridian({required this.raHour, required this.thetaRad});

  final int raHour;
  final double thetaRad;
}

final class SkyGraticule {
  const SkyGraticule({
    required this.pole,
    required this.declinationRings,
    required this.raMeridians,
  });

  final Offset pole;
  final List<DeclinationRing> declinationRings;
  final List<RaMeridian> raMeridians;
}

final class _RawStar {
  const _RawStar(
    this.id,
    this.name,
    this.designation,
    this.catalogTag,
    this.raDeg,
    this.decDeg,
    this.mag, {
    this.warm = false,
  });

  final String id;
  final String name;
  final String designation;
  final String catalogTag;
  final double raDeg;
  final double decDeg;
  final double mag;
  final bool warm;
}

final class _RawDeepSkyObject {
  const _RawDeepSkyObject(
    this.id,
    this.catalogId,
    this.name,
    this.kind,
    this.raDeg,
    this.decDeg,
    this.distanceText, {
    this.angleDeg = 0.0,
  });

  final String id;
  final String catalogId;
  final String name;
  final DeepSkyKind kind;
  final double raDeg;
  final double decDeg;
  final String distanceText;
  final double angleDeg;
}

/// Real J2000 bright northern-hemisphere & Apollo 37 navigation stars.
const List<_RawStar> _j2000Stars = [
  _RawStar('polaris', 'POLARIS', 'ALP UMI', 'APOLLO #05', 37.95, 89.26, 1.98, warm: true),
  _RawStar('kochab', 'KOCHAB', 'BET UMI', 'URSA MINOR', 222.68, 74.16, 2.08, warm: true),
  _RawStar('pherkad', 'PHERKAD', 'GAM UMI', 'URSA MINOR', 230.18, 71.83, 3.05),
  _RawStar('caph', 'CAPH', 'BET CAS', 'CASSIOPEIA', 2.29, 59.15, 2.27),
  _RawStar('schedar', 'SCHEDAR', 'ALP CAS', 'CASSIOPEIA', 10.13, 56.54, 2.23, warm: true),
  _RawStar('navi', 'NAVI', 'GAM CAS', 'APOLLO #03', 14.18, 60.72, 2.47),
  _RawStar('ruchbah', 'RUCHBAH', 'DEL CAS', 'CASSIOPEIA', 21.45, 60.24, 2.68),
  _RawStar('segin', 'SEGIN', 'EPS CAS', 'CASSIOPEIA', 28.60, 63.67, 3.37),
  _RawStar('dubhe', 'DUBHE', 'ALP UMA', 'URSA MAJOR', 165.93, 61.75, 1.79, warm: true),
  _RawStar('merak', 'MERAK', 'BET UMA', 'URSA MAJOR', 165.46, 56.38, 2.37),
  _RawStar('phecda', 'PHECDA', 'GAM UMA', 'URSA MAJOR', 178.46, 53.69, 2.44),
  _RawStar('megrez', 'MEGREZ', 'DEL UMA', 'URSA MAJOR', 183.86, 57.03, 3.31),
  _RawStar('alioth', 'ALIOTH', 'EPS UMA', 'URSA MAJOR', 193.51, 55.96, 1.77),
  _RawStar('mizar', 'MIZAR', 'ZET UMA', 'URSA MAJOR', 200.98, 54.93, 2.23),
  _RawStar('alkaid', 'ALKAID', 'ETA UMA', 'APOLLO #27', 206.89, 49.31, 1.86),
  _RawStar('dnoces', 'DNOCES', 'IOT UMA', 'APOLLO #20', 134.80, 48.04, 3.14),
  _RawStar('almach', 'ALMACH', 'GAM AND', 'ANDROMEDA', 30.97, 42.33, 2.10, warm: true),
  _RawStar('algol', 'ALGOL', 'BET PER', 'PERSEUS', 47.04, 40.96, 2.12),
  _RawStar('mirfak', 'MIRFAK', 'ALP PER', 'PERSEUS', 51.08, 49.86, 1.79, warm: true),
  _RawStar('capella', 'CAPELLA', 'ALP AUR', 'AURIGA', 79.17, 46.00, 0.08, warm: true),
  _RawStar('menkalinan', 'MENKALINAN', 'BET AUR', 'AURIGA', 89.88, 44.95, 1.90),
  _RawStar('thuban', 'THUBAN', 'ALP DRA', 'DRACO', 211.10, 64.38, 3.65),
  _RawStar('corcaroli', 'COR CAROLI', 'ALP CVN', 'CANES VEN', 194.01, 38.32, 2.90),
  _RawStar('taniaaus', 'TANIA AUS', 'MU UMA', 'URSA MAJOR', 155.58, 41.50, 3.05),
];

const List<List<String>> _asterismChains = [
  ['caph', 'schedar', 'navi', 'ruchbah', 'segin'],
  ['dubhe', 'merak', 'phecda', 'megrez', 'dubhe'],
  ['megrez', 'alioth', 'mizar', 'alkaid'],
];

const List<_RawStar> _j2000RichStars = [
  _RawStar('yildun', 'YILDUN', 'DEL UMI', 'URSA MINOR', 263.05, 86.59, 4.35),
  _RawStar('urodelus', 'EPS UMI', 'EPS UMI', 'URSA MINOR', 251.49, 82.04, 4.21, warm: true),
  _RawStar('ahfa', 'ZET UMI', 'ZET UMI', 'URSA MINOR', 236.01, 77.79, 4.29),
  _RawStar('anwar', 'ETA UMI', 'ETA UMI', 'URSA MINOR', 244.38, 75.76, 4.95),
  _RawStar('giausar', 'GIAUSAR', 'LAM DRA', 'DRACO', 172.85, 69.33, 3.85, warm: true),
  _RawStar('kappa_dra', 'KAP DRA', 'KAP DRA', 'DRACO', 188.37, 69.79, 3.87),
  _RawStar('edasich', 'EDASICH', 'IOT DRA', 'DRACO', 231.23, 58.97, 3.29, warm: true),
  _RawStar('athebyne', 'ATHEBYNE', 'ETA DRA', 'DRACO', 246.00, 61.51, 2.73, warm: true),
  _RawStar('aldhibah', 'ALDHIBAH', 'ZET DRA', 'DRACO', 257.20, 65.71, 3.17),
  _RawStar('eltanin', 'ELTANIN', 'GAM DRA', 'APOLLO #33', 269.15, 51.49, 2.24, warm: true),
  _RawStar('rastaban', 'RASTABAN', 'BET DRA', 'DRACO', 262.61, 52.30, 2.79, warm: true),
  _RawStar('errai', 'ERRAI', 'GAM CEP', 'CEPHEUS', 354.84, 77.63, 3.21, warm: true),
  _RawStar('alfirk', 'ALFIRK', 'BET CEP', 'CEPHEUS', 322.16, 70.56, 3.23),
  _RawStar('alderamin', 'ALDERAMIN', 'ALP CEP', 'CEPHEUS', 319.64, 62.59, 2.45),
  _RawStar('delta_per', 'DEL PER', 'DEL PER', 'PERSEUS', 55.73, 47.79, 3.01),
  _RawStar('eps_per', 'EPS PER', 'EPS PER', 'PERSEUS', 59.46, 40.01, 2.90),
  _RawStar('gamma_per', 'GAM PER', 'GAM PER', 'PERSEUS', 46.20, 53.51, 2.91, warm: true),
  _RawStar('hassaleh', 'HASSALEH', 'IOT AUR', 'AURIGA', 74.25, 33.17, 2.69, warm: true),
  _RawStar('mahasim', 'MAHASIM', 'THE AUR', 'AURIGA', 89.93, 37.21, 2.65),
  _RawStar('muscida', 'MUSCIDA', 'OMI UMA', 'URSA MAJOR', 127.57, 60.72, 3.35, warm: true),
  _RawStar('talitha_bor', 'TALITHA', 'KAP UMA', 'URSA MAJOR', 135.91, 47.16, 3.57),
  _RawStar('alpha_lyn', 'ALP LYN', 'ALP LYN', 'LYNX', 140.26, 34.39, 3.14, warm: true),
  _RawStar('mirach', 'MIRACH', 'BET AND', 'ANDROMEDA', 17.43, 35.62, 2.07, warm: true),
  _RawStar('alpha_cam', 'ALP CAM', 'ALP CAM', 'CAMELOPARD', 73.51, 66.34, 4.29),
  _RawStar('beta_cam', 'BET CAM', 'BET CAM', 'CAMELOPARD', 75.85, 60.44, 4.03, warm: true),
  _RawStar('miram', 'MIRAM', 'ETA PER', 'PERSEUS', 42.67, 55.90, 3.76, warm: true),
  _RawStar('almaaz', 'ALMAAZ', 'EPS AUR', 'AURIGA', 75.49, 43.82, 3.03),
  _RawStar('haedus', 'HAEDUS II', 'ETA AUR', 'AURIGA', 76.63, 41.23, 3.17),
  _RawStar('theta_uma', 'THE UMA', 'THE UMA', 'URSA MAJOR', 143.22, 51.68, 3.17),
  _RawStar('psi_uma', 'PSI UMA', 'PSI UMA', 'URSA MAJOR', 167.42, 44.50, 3.01, warm: true),
  _RawStar('chi_uma', 'AL KAPHRAH', 'CHI UMA', 'URSA MAJOR', 176.51, 47.78, 3.71, warm: true),
  _RawStar('chara', 'CHARA', 'BET CVN', 'CANES VEN', 188.44, 41.36, 4.26),
];

const List<List<String>> _richAsterismChains = [
  ['polaris', 'yildun', 'urodelus', 'ahfa', 'kochab', 'pherkad', 'anwar', 'ahfa'],
  ['gamma_per', 'mirfak', 'delta_per', 'eps_per'],
  ['mirfak', 'algol'],
  ['capella', 'menkalinan', 'mahasim'],
  ['giausar', 'kappa_dra', 'thuban', 'edasich', 'athebyne', 'aldhibah'],
  ['dubhe', 'muscida', 'dnoces'],
];

const List<_RawDeepSkyObject> _j2000MessierObjects = [
  _RawDeepSkyObject('m31', 'M31', 'ANDROMEDA GALAXY', DeepSkyKind.galaxy, 10.68, 41.27, '2.54 MLY', angleDeg: 35.0),
  _RawDeepSkyObject('m81', 'M81', 'BODE GALAXY', DeepSkyKind.galaxy, 148.89, 69.07, '11.8 MLY', angleDeg: -28.0),
  _RawDeepSkyObject('m51', 'M51', 'WHIRLPOOL GALAXY', DeepSkyKind.galaxy, 202.47, 47.20, '23.0 MLY', angleDeg: 18.0),
  _RawDeepSkyObject('m101', 'M101', 'PINWHEEL GALAXY', DeepSkyKind.galaxy, 210.80, 54.35, '20.9 MLY'),
  _RawDeepSkyObject('m34', 'M34', 'SPIRAL CLUSTER', DeepSkyKind.cluster, 40.52, 42.78, '1.50 KLY'),
  _RawDeepSkyObject('ngc869', 'NGC 869', 'DOUBLE CLUSTER', DeepSkyKind.cluster, 34.75, 57.13, '7.50 KLY'),
  _RawDeepSkyObject('m97', 'M97', 'OWL NEBULA', DeepSkyKind.nebula, 168.70, 55.02, '2.03 KLY'),
  _RawDeepSkyObject('m103', 'M103', 'CASSIOPEIA CLST', DeepSkyKind.cluster, 23.33, 60.65, '8.50 KLY'),
];
