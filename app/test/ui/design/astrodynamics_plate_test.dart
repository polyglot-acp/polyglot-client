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
    });
  });
}

final class _StubBackdropPlugin implements AtmosphereBackdropPlugin {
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
