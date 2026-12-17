import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/ui/design/astrodynamics_plate.dart';
import 'package:polyglot/ui/design/atmosphere_backdrop.dart';
import 'package:polyglot/ui/design/atmosphere_registry.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';

void main() {
  group('AstrodynamicsPlate orbital mechanics & 3D projection', () {
    test('computes exact Earth->Mars Hohmann transfer ellipse and Vis-Viva speeds', () {
      final plate = AstrodynamicsPlate.instance;

      expect(plate.r2 / plate.r1, closeTo(1.5237, 0.001));
      expect(plate.semiMajorAxis, closeTo((plate.r1 + plate.r2) / 2.0, 0.01));
      expect(plate.semiMinorAxis, closeTo(math.sqrt(plate.r1 * plate.r2), 0.1));
      expect(
        plate.eccentricity,
        closeTo((plate.r2 - plate.r1) / (plate.r2 + plate.r1), 0.001),
      );

      expect((plate.periapsis.position - plate.focus).distance, closeTo(plate.r1, 0.2));
      expect((plate.apoapsis.position - plate.focus).distance, closeTo(plate.r2, 0.2));
      expect(
        (plate.periapsis.position - plate.apoapsis.position).distance,
        closeTo(plate.r1 + plate.r2, 0.2),
      );

      // Vis-Viva: ~32.73 km/s at periapsis, ~21.48 km/s at apoapsis
      expect(plate.periapsis.speedKmS, closeTo(32.73, 0.1));
      expect(plate.apoapsis.speedKmS, closeTo(21.48, 0.1));
      expect(plate.periapsis.speedKmS, greaterThan(plate.apoapsis.speedKmS));
    });

    test('round-trips 3D orbital projection and exact ray-plane pointer unprojection', () {
      const cam = OrbitalCamera(
        pitchRad: 25.0 * math.pi / 180.0,
        yawRad: -12.0 * math.pi / 180.0,
        focalLength: 2100.0,
        origin: Offset(600, 410),
      );
      const sampleX = 240.0;
      const sampleY = -175.0;
      final projected = AstrodynamicsPlate.projectOrbital3D(
        x: sampleX,
        y: sampleY,
        camera: cam,
      );
      final hit = AstrodynamicsPlate.unprojectPointerToOrbitalPlane(
        screenPoint: projected.position,
        camera: cam,
      );

      expect(hit, isNotNull);
      expect(hit!.orbitalPosition.dx, closeTo(sampleX, 0.5));
      expect(hit.orbitalPosition.dy, closeTo(sampleY, 0.5));
    });

    test('places CR3BP L4 at exact equilateral 60-deg triangle with F1 and M2', () {
      final plate = AstrodynamicsPlate.instance;
      expect((plate.apoapsis.position - plate.focus).distance, closeTo(plate.r2, 0.2));
      expect((plate.lagrangeL4 - plate.focus).distance, closeTo(plate.r2, 0.2));
      expect((plate.lagrangeL4 - plate.apoapsis.position).distance, closeTo(plate.r2, 0.2));
    });

    test('projects real J2000 navigation stars and deterministic DSKY telemetry', () {
      final plate = AstrodynamicsPlate.instance;
      final ids = plate.stars.map((s) => s.id).toSet();
      expect(ids, containsAll(<String>['polaris', 'navi', 'alkaid', 'dubhe']));
      expect(plate.asterisms, hasLength(11));

      const sample = 'CR3BP L4 / TROJAN';
      expect(AstrodynamicsPlate.decodeTelemetryText(sample, 1.0, 5), sample);
      expect(
        AstrodynamicsPlate.decodeTelemetryText(sample, 0.35, 5),
        startsWith('CR3BP'),
      );
    });
  });

  group('Pluggable AtmosphereBackdropRegistry & widgets', () {
    test('registers built-in plugins and supports custom extensions', () {
      ensureBuiltinAtmospherePluginsRegistered();
      final builtinIds =
          AtmosphereBackdropRegistry.instance.list().map((p) => p.id).toList();
      expect(builtinIds, containsAll(<String>['kepler-orbital', 'minimal-halo', 'none']));
      expect(
        AtmosphereBackdropRegistry.instance.resolve('nonexistent').id,
        AtmosphereBackdropRegistry.defaultPluginId,
      );

      final customReg = AtmosphereBackdropRegistry.createForTest();
      customReg.register(_StubBackdropPlugin());
      expect(customReg.resolve('custom-test').id, 'custom-test');
    });

    testWidgets('renders AstrodynamicsBackdropStage cleanly across themes and modes', (
      tester,
    ) async {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(1280, 800),
            disableAnimations: true,
          ),
          child: MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: const Scaffold(
              body: AstrodynamicsBackdropStage(
                remoteMode: false,
                child: Center(child: Text('Hero')),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Hero'), findsOneWidget);
      expect(find.byType(EmptyStateAtmosphere), findsOneWidget);

      // Remote mode + Light theme + Minimal Glow plugin switch
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(1280, 800),
            disableAnimations: true,
          ),
          child: MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.light,
              accentId: 'supernova',
            ),
            home: const Scaffold(
              body: AstrodynamicsBackdropStage(
                remoteMode: true,
                pluginId: 'minimal-halo',
                child: Center(child: Text('Remote')),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Remote'), findsOneWidget);

      // Light mode Kepler orbital clips its canvas and supports hoisted dimChild: false
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(1280, 800),
            disableAnimations: true,
          ),
          child: MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.light,
              accentId: 'supernova',
            ),
            home: const Scaffold(
              body: AstrodynamicsBackdropStage(
                dimChild: false,
                pluginId: 'kepler-orbital',
                child: Column(
                  children: [
                    Text('TitleBar'),
                    Expanded(
                      child: AmbientObservatoryFade(
                        child: Center(child: Text('HoistedHero')),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('TitleBar'), findsOneWidget);
      expect(find.text('HoistedHero'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(EmptyStateAtmosphere),
          matching: find.byType(ClipRect),
        ),
        findsAtLeastNWidgets(1),
      );

      // Clean canvas disables the orbital CustomPaint entirely
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(1280, 800),
            disableAnimations: true,
          ),
          child: MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.light,
              accentId: 'supernova',
            ),
            home: const Scaffold(
              body: AstrodynamicsBackdropStage(
                pluginId: 'none',
                child: Center(child: Text('Clean')),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Clean'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(EmptyStateAtmosphere),
          matching: find.byType(CustomPaint),
        ),
        findsNothing,
      );
    });

    test('AppSettings persists atmospherePluginId with kepler-orbital default', () {
      const defaults = AppSettings();
      expect(defaults.atmospherePluginId, AppSettings.defaultAtmospherePluginId);

      final updated = defaults.copyWith(atmospherePluginId: 'none');
      final roundTrip = AppSettings.fromJson(updated.toJson());
      expect(roundTrip.atmospherePluginId, 'none');

      final missing = AppSettings.fromJson(const <String, Object?>{});
      expect(missing.atmospherePluginId, 'kepler-orbital');
      expect(missing.atmospherePluginOptions, isEmpty);

      final withOpts = defaults.copyWith(
        atmospherePluginOptions: const {
          'system': 'cislunar',
          'complexity': 'rich',
        },
      );
      final optsRoundTrip = AppSettings.fromJson(withOpts.toJson());
      expect(optsRoundTrip.atmospherePluginOptions['system'], 'cislunar');
      expect(optsRoundTrip.atmospherePluginOptions['complexity'], 'rich');
    });

    test('exposes three declarative plugin switches on kepler-orbital', () {
      ensureBuiltinAtmospherePluginsRegistered();
      final kepler = AtmosphereBackdropRegistry.instance.resolve('kepler-orbital');
      expect(
        kepler.options.map((o) => o.key).toList(),
        ['system', 'complexity', 'frameRate'],
      );
      expect(
        kepler.options[0].choices.map((c) => c.value).toList(),
        ['earth-mars', 'cislunar'],
      );
      expect(
        kepler.options[1].choices.map((c) => c.value).toList(),
        ['standard', 'rich'],
      );
      expect(
        kepler.options[2].choices.map((c) => c.value).toList(),
        ['60', '120', 'native'],
      );
      expect(kepler.options[2].defaultValue, '120');
    });

    test('computes rich Earth-Mars geometry and physically grounded Cislunar plate', () {
      final plate = AstrodynamicsPlate.instance;
      expect((plate.lagrangeL5 - plate.focus).distance, closeTo(plate.r2, 0.2));
      expect((plate.lagrangeL5 - plate.apoapsis.position).distance, closeTo(plate.r2, 0.2));
      expect(
        plate.inclinedRing3D.map((p) => p.z.abs()).reduce(math.max),
        greaterThan(40.0),
      );
      expect(plate.richStars.length, greaterThanOrEqualTo(15));
      expect(plate.messierObjects.map((m) => m.id), containsAll(['m31', 'm81']));
      expect(plate.graticule.declinationRings, hasLength(4));
      expect(plate.graticule.raMeridians, hasLength(12));

      final cis = CislunarPlate.instance;
      expect(cis.moonRel.distance, closeTo(cis.rMoon, 0.2));
      expect(cis.l1.distance / cis.rMoon, closeTo(0.8491, 0.001));
      expect(cis.l2.distance / cis.rMoon, closeTo(1.1557, 0.001));
      expect(cis.l3.distance / cis.rMoon, closeTo(1.0051, 0.001));
      expect(cis.l4.distance, closeTo(cis.rMoon, 0.2));
      expect((cis.l4 - cis.moonRel).distance, closeTo(cis.rMoon, 0.2));
      expect(cis.l5.distance, closeTo(cis.rMoon, 0.2));
      expect((cis.l5 - cis.moonRel).distance, closeTo(cis.rMoon, 0.2));

      final tli = CislunarPlate.evaluateProbe(0.0);
      final l1Cross = CislunarPlate.evaluateProbe(4.0 / 12.0);
      final perilune = CislunarPlate.evaluateProbe(0.5);
      expect(tli.speedKmS, greaterThan(9.5));
      expect(perilune.speedKmS, greaterThan(l1Cross.speedKmS));
      expect(tli.tangent.distance, closeTo(1.0, 0.01));
      expect(perilune.tangent.distance, closeTo(1.0, 0.01));

      expect(CislunarPlate.evaluateNrhoPoint3D(0.0).z, lessThan(0.0));
      expect(CislunarPlate.evaluateNrhoPoint3D(math.pi).z, greaterThan(100.0));

      expect(
        AstrodynamicsPlate.computeJulianDate(
          DateTime.utc(2000, 1, 1, 12, 0, 0).millisecondsSinceEpoch,
        ),
        closeTo(2451545.0, 0.0001),
      );
      expect(AstrodynamicsPlate.formatLightTime(1.28), '1.28S');
      expect(AstrodynamicsPlate.formatLightTime(378.0), '06M 18S');
    });

    test('drives all Earth-Mars & Cislunar bodies from ONE physical clock obeying Kepler 3rd Law', () {
      expect(AstrodynamicsPlate.solveKeplerTrueAnomalyDeg(0.0, 0.2075), closeTo(0.0, 0.001));
      expect(AstrodynamicsPlate.solveKeplerTrueAnomalyDeg(180.0, 0.2075), closeTo(180.0, 0.001));
      expect(AstrodynamicsPlate.solveKeplerTrueAnomalyDeg(90.0, 0.2075), greaterThan(90.0));

      final launch = AstrodynamicsPlate.evaluateEarthMarsSystemAtDays(0.0);
      expect(launch.probeNuDeg, closeTo(0.0, 0.01));
      expect(launch.phaseDiffDeg, closeTo(44.35, 0.5));

      final arrival = AstrodynamicsPlate.evaluateEarthMarsSystemAtDays(
        AstrodynamicsPlate.hohmannPeriodDays * 0.5,
      );
      expect(arrival.probeNuDeg, closeTo(180.0, 0.01));
      final apoRel =
          AstrodynamicsPlate.instance.apoapsis.position -
          AstrodynamicsPlate.instance.focus;
      expect((arrival.marsRel - apoRel).distance, lessThan(0.5));

      expect(
        AstrodynamicsPlate.earthSiderealPeriodDays,
        lessThan(AstrodynamicsPlate.hohmannPeriodDays),
      );
      expect(
        AstrodynamicsPlate.hohmannPeriodDays,
        lessThan(AstrodynamicsPlate.marsSiderealPeriodDays),
      );

      final cis0 = CislunarPlate.evaluateSystemAtDays(0.0);
      final cisQtr = CislunarPlate.evaluateSystemAtDays(
        AstrodynamicsPlate.moonSiderealPeriodDays * 0.25,
      );
      final moonDeltaDeg =
          (((cisQtr.moonAngleDeg - cis0.moonAngleDeg) % 360.0) + 360.0) % 360.0;
      expect(moonDeltaDeg, closeTo(90.0, 0.5));

      final cisApollo = CislunarPlate.evaluateSystemAtDays(
        AstrodynamicsPlate.apolloFreeReturnPeriodDays,
      );
      expect(cisApollo.probe.phase01, closeTo(0.0, 0.02));

      final cisNrho = CislunarPlate.evaluateSystemAtDays(
        AstrodynamicsPlate.nrhoPeriodDays,
      );
      expect(cisNrho.gatewayNuDeg, closeTo(0.0, 0.5));
      expect(AstrodynamicsPlate.nrhoPeriodDays, closeTo(6.562, 0.01));
      expect(CislunarPlate.instance.tliPoint.distance, closeTo(CislunarPlate.instance.rLeo, 0.5));
    });

    test('rendezvous accurately with Earth & Mars on EVERY NASA Conjunction-Class round-trip cycle', () {
      expect(
        AstrodynamicsPlate.earthMarsMissionCycleDays,
        closeTo(2.0 * AstrodynamicsPlate.earthMarsSynodicPeriodDays, 0.05),
      );
      expect(AstrodynamicsPlate.marsStayDays, closeTo(454.3, 0.2));

      for (final cycleIdx in const [0, 1, 4]) {
        final t0 = cycleIdx * AstrodynamicsPlate.earthMarsMissionCycleDays;
        final tMarsArrive = t0 + AstrodynamicsPlate.hohmannHalfTransferDays;
        final tReturnDepart = tMarsArrive + AstrodynamicsPlate.marsStayDays;
        final tEarthArrive =
            tReturnDepart + AstrodynamicsPlate.hohmannHalfTransferDays;

        final dep = AstrodynamicsPlate.evaluateEarthMarsSystemAtDays(t0 + 0.001);
        expect(dep.missionPhase, EarthMarsMissionPhase.outbound);
        expect((dep.probeRel - dep.earthRel).distance, lessThan(0.5));

        final arrMars =
            AstrodynamicsPlate.evaluateEarthMarsSystemAtDays(tMarsArrive - 0.001);
        expect(arrMars.missionPhase, EarthMarsMissionPhase.outbound);
        expect((arrMars.probeRel - arrMars.marsRel).distance, lessThan(0.5));

        final midStay =
            AstrodynamicsPlate.evaluateEarthMarsSystemAtDays(tMarsArrive + 120.0);
        expect(midStay.missionPhase, EarthMarsMissionPhase.marsStay);
        expect((midStay.probeRel - midStay.marsRel).distance, lessThan(0.01));

        final depMars = AstrodynamicsPlate.evaluateEarthMarsSystemAtDays(
          tReturnDepart + 0.001,
        );
        expect(depMars.missionPhase, EarthMarsMissionPhase.returnLeg);
        expect((depMars.probeRel - depMars.marsRel).distance, lessThan(0.5));

        final arrEarth = AstrodynamicsPlate.evaluateEarthMarsSystemAtDays(
          tEarthArrive - 0.001,
        );
        expect(arrEarth.missionPhase, EarthMarsMissionPhase.returnLeg);
        expect((arrEarth.probeRel - arrEarth.earthRel).distance, lessThan(0.5));

        final midPark =
            AstrodynamicsPlate.evaluateEarthMarsSystemAtDays(tEarthArrive + 200.0);
        expect(midPark.missionPhase, EarthMarsMissionPhase.earthPark);
        expect((midPark.probeRel - midPark.earthRel).distance, lessThan(0.01));
        expect(midPark.parkingRingOpacity, 1.0);
        expect(midPark.parkingRingRadiusScale, 1.0);
        expect(midPark.probeVisibility, 0.0);
      }

      // Smooth C0 continuity across all 4 capture/separation boundaries
      final t0 = AstrodynamicsPlate.earthMarsMissionCycleDays;
      final tMarsArrive = t0 + AstrodynamicsPlate.hohmannHalfTransferDays;
      final tReturnDepart = tMarsArrive + AstrodynamicsPlate.marsStayDays;
      final tEarthArrive =
          tReturnDepart + AstrodynamicsPlate.hohmannHalfTransferDays;
      for (final boundary in [t0, tMarsArrive, tReturnDepart, tEarthArrive]) {
        final before = AstrodynamicsPlate.evaluateEarthMarsSystemAtDays(
          boundary - 0.01,
        );
        final after = AstrodynamicsPlate.evaluateEarthMarsSystemAtDays(
          boundary + 0.01,
        );
        expect((before.ellipseOpacity - after.ellipseOpacity).abs(), lessThan(0.02));
        expect((before.probeVisibility - after.probeVisibility).abs(), lessThan(0.02));
        expect(
          (before.velocityVectorScale - after.velocityVectorScale).abs(),
          lessThan(0.02),
        );
        expect(
          (before.parkingRingOpacity - after.parkingRingOpacity).abs(),
          lessThan(0.02),
        );
        expect(
          (before.trailFadeOpacity - after.trailFadeOpacity).abs(),
          lessThan(0.02),
        );
        final dOmega = (before.activeOmegaDeg - after.activeOmegaDeg).abs();
        expect(math.min(dOmega, 360.0 - dOmega), lessThan(0.1));
      }

      final switchMoment = AstrodynamicsPlate.evaluateEarthMarsSystemAtDays(
        tMarsArrive + 24.0,
      );
      expect(switchMoment.ellipseOpacity, closeTo(0.0, 0.0001));
    });

    testWidgets('renders all 2x2 orbital system and complexity combinations cleanly', (
      tester,
    ) async {
      for (final system in const ['earth-mars', 'cislunar']) {
        for (final complexity in const ['standard', 'rich']) {
          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(
                size: Size(1280, 800),
                disableAnimations: true,
              ),
              child: MaterialApp(
                theme: buildPolyglotTheme(
                  brightness: Brightness.dark,
                  accentId: 'supernova',
                ),
                home: Scaffold(
                  body: AstrodynamicsBackdropStage(
                    pluginId: 'kepler-orbital',
                    pluginOptions: {
                      'system': system,
                      'complexity': complexity,
                    },
                    child: Center(child: Text('$system:$complexity')),
                  ),
                ),
              ),
            ),
          );
          expect(find.text('$system:$complexity'), findsOneWidget);
          expect(
            find.descendant(
              of: find.byType(EmptyStateAtmosphere),
              matching: find.byType(CustomPaint),
            ),
            findsOneWidget,
          );
        }
      }
    });
  });
}

final class _StubBackdropPlugin extends AtmosphereBackdropPlugin {
  @override
  String get id => 'custom-test';
  @override
  String get labelZh => '测试背景';
  @override
  String get labelEn => 'Test Backdrop';
  @override
  String get descriptionZh => '单元测试插件';
  @override
  String get descriptionEn => 'Unit test plugin';

  @override
  Widget build(BuildContext context, AtmosphereRenderContext renderContext) =>
      const SizedBox.shrink();
}
