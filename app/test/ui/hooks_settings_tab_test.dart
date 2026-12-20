import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/hooks_config_service.dart';
import 'package:polyglot/session/hooks/hook_config_models.dart';
import 'package:polyglot/session/hooks/session_hook_pipeline.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/settings/hooks_settings_tab.dart';

void main() {
  Widget wrapTab(HooksSettingsTab tab) => MaterialApp(
    theme: buildPolyglotTheme(
      brightness: Brightness.dark,
      accentId: 'supernova',
    ),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    home: Scaffold(
      body: SizedBox(
        width: 720,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: tab,
        ),
      ),
    ),
  );

  testWidgets(
    'HooksSettingsTab renders built-in toggle, workspace SHA-256 trust flow, and user CRUD',
    (WidgetTester tester) async {
      final tmpDir = Directory.systemTemp.createTempSync('polyglot_hooks_ui_');
      final wsDir = Directory(p.join(tmpDir.path, 'repo'))..createSync();
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final wsHooks = File(p.join(wsDir.path, '.polyglot', 'hooks.json'));
      wsHooks.parent.createSync(recursive: true);
      wsHooks.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'hooks': <Object?>[
            <String, Object?>{
              'id': 'ws-cmd-hook',
              'name': 'Workspace Command Check',
              'type': 'command',
              'events': <String>['before_prompt'],
              'command': 'echo',
              'args': <String>['{}'],
            },
          ],
        }),
      );

      final settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
      );
      final pipeline = SessionHookPipeline();
      final hooksService = HooksConfigService(
        userConfigFilePath: p.join(tmpDir.path, 'hooks.json'),
        trustStoreFilePath: p.join(tmpDir.path, 'hook_trust.json'),
        pipeline: pipeline,
      );
      addTearDown(hooksService.dispose);

      await tester.runAsync(() async {
        await hooksService.load(workspacePath: wsDir.path);
        await hooksService.upsertUserRule(
          const HookRuleConfig(
            id: 'user-webhook-1',
            name: 'Audit Webhook',
            type: HookRuleType.http,
            events: <HookEventKind>[HookEventKind.afterTurn],
            url: 'https://hooks.example.com/audit',
          ),
        );
      });

      var hooksChangedCount = 0;
      final hooksChanged = Completer<void>();
      final openedPath = Completer<String>();

      tester.view.physicalSize = const Size(1200, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        wrapTab(
          HooksSettingsTab(
            settingsService: settingsService,
            hooksConfigService: hooksService,
            onHooksChanged: () {
              hooksChangedCount++;
              if (!hooksChanged.isCompleted) hooksChanged.complete();
            },
            onOpenFilePath: (path) {
              if (!openedPath.isCompleted) openedPath.complete(path);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verify built-in section, workspace untrusted card, and user rule render.
      expect(find.text('Recent session digest'), findsOneWidget);
      expect(find.text('Workspace Command Check'), findsOneWidget);
      expect(find.text('Audit Webhook'), findsOneWidget);
      expect(find.text('Trust workspace hooks'), findsOneWidget);

      Future<void> pumpUntil(bool Function() condition) async {
        for (var i = 0; i < 200 && !condition(); i++) {
          await tester.runAsync(() => Future<void>(() {}));
          await tester.pump();
        }
      }

      // Approve workspace trust via UI button.
      await tester.ensureVisible(find.text('Trust workspace hooks'));
      await tester.tap(find.text('Trust workspace hooks'));
      await pumpUntil(() => hooksChanged.isCompleted);
      await tester.pumpAndSettle();

      expect(hooksChanged.isCompleted, isTrue);
      expect(hooksService.workspaceSnapshot!.isTrusted, isTrue);
      expect(find.text('Revoke trust'), findsOneWidget);
      expect(hooksChangedCount, greaterThanOrEqualTo(1));

      // Open hooks.json button on the user section delegates to onOpenFilePath.
      final openButtons = find.text('Open hooks.json');
      expect(openButtons, findsNWidgets(2));
      await tester.ensureVisible(openButtons.last);
      await tester.tap(openButtons.last);
      await pumpUntil(() => openedPath.isCompleted);
      await tester.pumpAndSettle();
      expect(openedPath.isCompleted, isTrue);
      expect(await openedPath.future, endsWith('hooks.json'));
    },
  );
}
