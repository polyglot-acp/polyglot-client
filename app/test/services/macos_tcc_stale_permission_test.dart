import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/computer_use_engine.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/computer_use_service.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/settings/computer_use_settings_tab.dart';

final class _FakeMacTccProcessRunner implements ProcessRunner {
  _FakeMacTccProcessRunner({
    required this.axTrusted,
    required this.screenGranted,
    required this.cdHash,
    this.adHocSigned = true,
  });

  bool axTrusted;
  bool screenGranted;
  String cdHash;
  bool adHocSigned;
  final String bundleId = 'io.github.eicc27.polyglot';
  final List<(String exe, List<String> args)> commandsRun =
      <(String, List<String>)>[];

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async {
    commandsRun.add((executable, List<String>.unmodifiable(arguments)));
    if (executable == '/usr/bin/swift') {
      return CommandOutput(
        exitCode: 0,
        stdout: '$axTrusted,$screenGranted\n',
        stderr: '',
      );
    }
    if (executable == '/usr/bin/codesign') {
      final sigLine = adHocSigned
          ? 'Signature=adhoc'
          : 'Authority=Apple Development: Test';
      return CommandOutput(
        exitCode: 0,
        stdout: '',
        stderr: 'Executable=/Applications/polyglot.app/Contents/MacOS/polyglot\n'
            'Identifier=$bundleId\n'
            'CDHash=$cdHash\n'
            '$sigLine\n',
      );
    }
    if (executable == '/usr/bin/tccutil') {
      return const CommandOutput(
        exitCode: 0,
        stdout: 'Successfully reset\n',
        stderr: '',
      );
    }
    return const CommandOutput(exitCode: 0, stdout: '', stderr: '');
  }

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => null;

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

void main() {
  group('macOS stale TCC permission mismatch detection & recovery', () {
    test('parseMacCodesignInfo extracts adHocSigned, cdHash, and bundleIdentifier', () {
      final parsed = ComputerUseEngine.parseMacCodesignInfo(
        'Executable=/Applications/polyglot.app/Contents/MacOS/polyglot\n'
        'Identifier=io.github.eicc27.polyglot\n'
        'CDHash=a1b2c3d4e5f607080910\n'
        'Signature=adhoc\n',
      );
      expect(parsed.adHocSigned, isTrue);
      expect(parsed.cdHash, 'a1b2c3d4e5f607080910');
      expect(parsed.bundleIdentifier, 'io.github.eicc27.polyglot');
    });

    test('detects stale permission after CDHash change and resets via tccutil', () async {
      final tempDir = await Directory.systemTemp.createTemp('polyglot_tcc_');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });
      final stateFile = p.join(tempDir.path, 'macos_tcc_grants.json');

      final runner = _FakeMacTccProcessRunner(
        axTrusted: true,
        screenGranted: true,
        cdHash: '1111aaaa',
        adHocSigned: true,
      );
      final engine = ComputerUseEngine(
        processRunner: runner,
        platformOverride: 'macos',
        macTccStateFilePath: stateFile,
      );

      // 1. Initial granted check persists CDHash for both permissions.
      final grantedReport = await engine.checkReadiness();
      expect(grantedReport.isStandardReady, isTrue);
      expect(File(stateFile).existsSync(), isTrue);

      // 2. Simulate reinstall/rebuild with a new ad-hoc CDHash where macOS rejects both.
      runner
        ..cdHash = '2222bbbb'
        ..axTrusted = false
        ..screenGranted = false;

      final staleReport = await engine.checkReadiness();
      expect(staleReport.isStandardReady, isFalse);
      final axItem = staleReport.checks.firstWhere(
        (c) => c.id == 'mac_accessibility',
      );
      final screenItem = staleReport.checks.firstWhere(
        (c) => c.id == 'mac_screen',
      );
      expect(axItem.staleAfterSignatureChange, isTrue);
      expect(axItem.adHocSignatureRisk, isTrue);
      expect(axItem.actionLabel, 'Reset & Re-open');
      expect(screenItem.staleAfterSignatureChange, isTrue);
      expect(screenItem.adHocSignatureRisk, isTrue);

      // 3. Resetting Accessibility runs tccutil reset Accessibility <bundleId>
      //    and clears the stale stored CDHash.
      final ok = await engine.resetAndOpenMacOsPermission('mac_accessibility');
      expect(ok, isTrue);
      expect(
        runner.commandsRun.any(
          (cmd) =>
              cmd.$1 == '/usr/bin/tccutil' &&
              cmd.$2.length == 3 &&
              cmd.$2[0] == 'reset' &&
              cmd.$2[1] == 'Accessibility' &&
              cmd.$2[2] == 'io.github.eicc27.polyglot',
        ),
        isTrue,
      );

      // Next check now shows adHocSignatureRisk (true) without staleAfterSignatureChange.
      final afterReset = await engine.checkReadiness();
      final axAfter = afterReset.checks.firstWhere(
        (c) => c.id == 'mac_accessibility',
      );
      expect(axAfter.staleAfterSignatureChange, isFalse);
      expect(axAfter.adHocSignatureRisk, isTrue);
    });

    testWidgets(
      'ComputerUseSettingsTab renders dynamic outdated-after-update guide and Reset & Re-open CTA',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        late Directory tempDir;
        late SettingsService settingsService;
        late AppPaths paths;
        late _FakeMacTccProcessRunner runner;
        late ComputerUseService cuService;

        await tester.runAsync(() async {
          tempDir = await Directory.systemTemp.createTemp('polyglot_tcc_ui_');
          paths = AppPaths(appDataDir: tempDir.path);
          settingsService = SettingsService(
            store: JsonStore(filePath: paths.settingsFilePath),
          );
          await settingsService.load();
          await settingsService.setComputerUseEnabled(true);

          final stateFile = p.join(
            paths.computerUseDirPath,
            'macos_tcc_grants.json',
          );
          runner = _FakeMacTccProcessRunner(
            axTrusted: true,
            screenGranted: false,
            cdHash: 'aaaa0001',
            adHocSigned: true,
          );
          final engine = ComputerUseEngine(
            processRunner: runner,
            platformOverride: 'macos',
            macTccStateFilePath: stateFile,
          );
          // Seed previous grant on build 1, then switch to build 2.
          await engine.checkReadiness();
          runner
            ..cdHash = 'bbbb0002'
            ..axTrusted = false
            ..screenGranted = false;

          cuService = ComputerUseService(
            settingsService: settingsService,
            paths: paths,
            processRunner: runner,
            engine: engine,
            isMacOverride: true,
          );
          await cuService.refreshReadiness();
        });

        addTearDown(() async {
          cuService.dispose();
          settingsService.dispose();
          if (tempDir.existsSync()) await tempDir.delete(recursive: true);
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: ComputerUseSettingsTab(
                  settingsService: settingsService,
                  computerUseService: cuService,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Accessibility was previously granted -> shows stale mismatch copy + Reset & Re-open.
        expect(
          find.text('Accessibility permission · Outdated after update'),
          findsOneWidget,
        );
        expect(find.text('Reset & Re-open'), findsOneWidget);

        // Screen Recording had no prior grant but is ad-hoc -> shows Reset Stale + Open Screen Recording.
        expect(find.text('Reset Stale'), findsOneWidget);
        expect(find.text('Open Screen Recording'), findsOneWidget);

        // Dynamic guidance banner explains why System Settings may still show ON.
        expect(
          find.byKey(const ValueKey<String>('mac-tcc-permission-guidance-banner')),
          findsOneWidget,
        );
      },
    );
  });
}
