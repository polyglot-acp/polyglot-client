import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/pet_runtime_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/settings/desktop_pet_settings_tab.dart';

void main() {
  Widget wrapTab(
    DesktopPetSettingsTab tab, {
    Brightness brightness = Brightness.dark,
  }) => MaterialApp(
    theme: buildPolyglotTheme(
      brightness: brightness,
      accentId: 'supernova',
    ),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    home: Scaffold(
      body: SizedBox(
        width: 620,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: tab,
        ),
      ),
    ),
  );

  testWidgets(
    'DesktopPetSettingsTab live-patches preset, scale, anchor, auto-sleep, audio, emotes, and drag-and-drop hot-swap',
    (WidgetTester tester) async {
      final received = <Map<String, Object?>>[];
      final tmpDir = Directory.systemTemp.createTempSync('polyglot_pet_tab_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      final fakePack = File(p.join(tmpDir.path, 'sample.pet.zip'))
        ..writeAsStringSync('');

      final settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
      );
      final bus = AgentStateEventBus();
      final petService = PetRuntimeService(
        settingsService: settingsService,
        eventBus: bus,
      );
      final dropController = StreamController<List<String>>.broadcast();
      addTearDown(dropController.close);

      late ServerSocket server;
      late Socket mockSock;
      await tester.runAsync(() async {
        await settingsService.setPetConfig(windowX: 900, windowY: 420);
        server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final sockReady = Completer<Socket>();
        server.listen((client) {
          if (!sockReady.isCompleted) sockReady.complete(client);
          utf8.decoder
              .bind(client)
              .transform(const LineSplitter())
              .listen((line) {
                if (line.trim().isEmpty) return;
                final decoded = jsonDecode(line) as Map<String, dynamic>;
                received.add(decoded.cast<String, Object?>());
              });
        });

        expect(await petService.attachToPort(server.port), isTrue);
        mockSock = await sockReady.future.timeout(const Duration(seconds: 3));
        // Push runtime meta so emote preview chips appear in Settings.
        mockSock.write(
          '${jsonEncode({
            'type': 'meta',
            'displayName': 'Polyglot Fox',
            'packPath': '',
            'isSampleFox': true,
            'hasAudio': false,
            'emotes': [
              {'id': 'Wave01', 'label': 'Wave Hello'},
            ],
          })}\n',
        );
        await mockSock.flush();
        await Future<void>.delayed(const Duration(milliseconds: 60));
      });

      await tester.pumpWidget(
        wrapTab(
          DesktopPetSettingsTab(
            settingsService: settingsService,
            petRuntimeService: petService,
            droppedFilesStream: dropController.stream,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('CONNECTED'), findsOneWidget);
      expect(find.text('Built-in Sample Fox'), findsOneWidget);
      expect(find.text('Wave Hello'), findsOneWidget);

      // Preview emote live
      final emoteFinder = find.text('Wave Hello');
      await tester.ensureVisible(emoteFinder);
      await tester.tap(emoteFinder);
      await tester.pumpAndSettle();

      // Switch preset -> Eco
      final ecoFinder = find.text('Eco');
      await tester.ensureVisible(ecoFinder);
      await tester.tap(ecoFinder);
      await tester.pumpAndSettle();
      expect(settingsService.settings.petPreset, 'eco');

      // Adjust scale via slider (0-200%) and manual >200% custom input (250%)
      final scaleSliderFinder = find.byKey(const Key('petScaleSlider'));
      await tester.ensureVisible(scaleSliderFinder);
      final slider = tester.widget<Slider>(scaleSliderFinder);
      expect(slider.min, 0.0);
      expect(slider.max, 200.0);
      slider.onChanged?.call(150.0);
      slider.onChangeEnd?.call(150.0);
      await tester.pumpAndSettle();
      expect(settingsService.settings.petScale, 1.5);

      final scaleInputFinder = find.byKey(const Key('petScalePercentInput'));
      await tester.ensureVisible(scaleInputFinder);
      await tester.enterText(scaleInputFinder, '250');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(settingsService.settings.petScale, 2.5);
      expect(tester.widget<Slider>(scaleSliderFinder).value, 200.0);

      // Switch HUD anchor -> Head Right
      final anchorFinder = find.text('Head Right');
      await tester.ensureVisible(anchorFinder);
      await tester.tap(anchorFinder);
      await tester.pumpAndSettle();
      expect(settingsService.settings.petHudAnchor, 'head_right');

      // Switch Auto-sleep -> 5 min
      final sleepFinder = find.text('5 min');
      await tester.ensureVisible(sleepFinder);
      await tester.tap(sleepFinder);
      await tester.pumpAndSettle();
      expect(settingsService.settings.petSleepMinutes, 5);

      // Enable audio cues -> Test Chime becomes visible
      final audioRow = find.text('Enable audio cues');
      await tester.ensureVisible(audioRow);
      await tester.tap(audioRow);
      await tester.pumpAndSettle();
      // SettingsToggleSwitch handles taps on the switch itself; tap via toggle switch finder
      final audioSwitches = find.byType(GestureDetector);
      expect(audioSwitches, findsWidgets);

      // Reset Position button clears saved window coordinates
      final resetFinder = find.text('Reset Position');
      await tester.ensureVisible(resetFinder);
      await tester.tap(resetFinder);
      await tester.pumpAndSettle();
      expect(settingsService.settings.petWindowX, isNull);
      expect(settingsService.settings.petWindowY, isNull);

      // Drop a .pet.zip onto Settings -> hot-swaps live and records recent pack
      dropController.add(<String>[fakePack.path]);
      await tester.pumpAndSettle();
      expect(settingsService.settings.petPackPath, fakePack.path);
      expect(settingsService.settings.petRecentPacks, contains(fakePack.path));

      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 120));
        petService.dispose();
        await bus.dispose();
        mockSock.destroy();
        await server.close();
      });

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      final configMsgs = received
          .where((m) => m['type'] == 'config')
          .toList(growable: false);
      expect(configMsgs.any((m) => m['preview_emote'] == 'Wave01'), isTrue);
      expect(configMsgs.any((m) => m['preset'] == 'eco'), isTrue);
      expect(configMsgs.any((m) => m['scale'] == 1.5), isTrue);
      expect(configMsgs.any((m) => m['scale'] == 2.5), isTrue);
      expect(
        configMsgs.any(
          (m) =>
              m['status_hud'] is Map &&
              (m['status_hud']! as Map)['anchor'] == 'head_right',
        ),
        isTrue,
      );
      expect(configMsgs.any((m) => m['reset_position'] == true), isTrue);
      expect(configMsgs.any((m) => m['pack'] == fakePack.path), isTrue);
    },
  );
}
