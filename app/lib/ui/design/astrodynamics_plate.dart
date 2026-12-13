import 'dart:math' as math;
import 'dart:ui';

/// Pure astrodynamics, 3D orbital projection & J2000 celestial cartography math
/// mirrored 1:1 with `polyglot-web/src/core/ui/astrodynamics.ts`.
///
/// - Keplerian Hohmann Transfer: Earth (1.000 AU) -> Mars (1.5237 AU),
///   exact eccentricity e = (r2 - r1) / (r2 + r1) = 0.20752.
/// - Vis-Viva equation: v(nu) = v_earth * sqrt(2 / r_AU - 1 / a_AU).
/// - Kepler's Second Law: d(nu)/dt proportional to (p / r(nu))^2.
/// - CR3BP Equilateral Lagrange Point L4 at exact -60 deg ahead of M2 on r2.
/// - Conformal North-Polar Stereographic Projection for J2000 navigation stars:
///   R(dec) = k * tan((90 deg - dec) / 2).
final class AstrodynamicsPlate {
  const AstrodynamicsPlate._({
    required this.focus,
    required this.r1,
    required this.r2,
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
    required this.protractorTicks,
    required this.stars,
    required this.asterisms,
  });

  static const double viewBoxWidth = 1200.0;
  static const double viewBoxHeight = 720.0;
  static const double earthOrbitalSpeedKmS = 29.7847;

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
  final List<ProtractorTick> protractorTicks;
  final List<ProjectedStar> stars;
  final List<AsterismSegment> asterisms;

  /// Lazily computed immutable singleton plate shared across frames.
  static final AstrodynamicsPlate instance = compute();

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

  static AstrodynamicsPlate compute() {
    const a = (_r1 + _r2) / 2.0;
    const c = (_r2 - _r1) / 2.0;
    const e = c / a;
    final b = math.sqrt(_r1 * _r2);
    final p = a * (1.0 - e * e);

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
      final raw = _j2000Stars[i];
      final stereoR =
          _stereoK * math.tan(((90.0 - raw.decDeg) / 2.0) * _degToRad);
      final theta = (raw.raDeg - _alpha0Deg) * _degToRad;
      final x = _pole.dx + stereoR * math.cos(theta);
      final y = _pole.dy - stereoR * math.sin(theta);
      if (x < 20 ||
          x > viewBoxWidth - 20 ||
          y < 18 ||
          y > viewBoxHeight - 18) {
        continue;
      }
      final radius = (1.62 - raw.mag * 0.22).clamp(0.78, 1.75);
      final opacity = (0.68 - raw.mag * 0.095).clamp(0.28, 0.74);
      final star = ProjectedStar(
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
        twinkleDelay: (i * 0.73) % 4.6,
        twinkleDur: 4.8 + ((i * 1.17) % 2.8),
      );
      stars.add(star);
      starMap[raw.id] = star;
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

    return AstrodynamicsPlate._(
      focus: _focus,
      r1: _r1,
      r2: _r2,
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
      protractorTicks: List.unmodifiable(ticks),
      stars: List.unmodifiable(stars),
      asterisms: List.unmodifiable(asterisms),
    );
  }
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
