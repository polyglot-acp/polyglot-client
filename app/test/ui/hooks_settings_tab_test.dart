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
      VoidCallback? onFakeAsyncMicrotask;
      await runZoned(
        () async {
          final tmpDir = Directory.systemTemp.createTempSync(
            'polyglot_hooks_ui_',
          );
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
          Completer<void>? nextHooksChanged;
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
                  final pending = nextHooksChanged;
                  if (pending != null && !pending.isCompleted) {
                    pending.complete();
                  }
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

          Future<void> waitForCompletion(
            Future<Object?> future,
            bool Function() isDone, {
            required String description,
            Duration timeout = const Duration(seconds: 15),
          }) async {
            final stopwatch = Stopwatch()..start();
            while (!isDone()) {
              final remaining = timeout - stopwatch.elapsed;
              if (remaining <= Duration.zero) {
                throw TimeoutException(
                  'Timed out after ${timeout.inSeconds}s waiting for $description',
                  timeout,
                );
              }
              if (tester.binding.microtaskCount > 0) {
                await tester.pump();
                continue;
              }
              final timedOut = await tester.runAsync<bool>(() async {
                final wake = Completer<void>();
                void trigger() {
                  if (!wake.isCompleted) wake.complete();
                }

                onFakeAsyncMicrotask = trigger;
                try {
                  if (isDone() || tester.binding.microtaskCount > 0) {
                    return false;
                  }
                  await Future.any<void>(<Future<void>>[
                    future.then<void>((_) {}),
                    wake.future,
                  ]).timeout(remaining);
                  return false;
                } on TimeoutException {
                  return true;
                } finally {
                  if (identical(onFakeAsyncMicrotask, trigger)) {
                    onFakeAsyncMicrotask = null;
                  }
                }
              });
              if (timedOut ?? false) {
                throw TimeoutException(
                  'Timed out after ${timeout.inSeconds}s waiting for $description',
                  timeout,
                );
              }
              await tester.pump();
            }
          }

          // Approve workspace trust via UI button.
          await tester.ensureVisible(find.text('Trust workspace hooks'));
          await tester.tap(find.text('Trust workspace hooks'));
          await waitForCompletion(
            hooksChanged.future,
            () => hooksChanged.isCompleted,
            description: 'onHooksChanged after tapping Trust workspace hooks',
          );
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
          await waitForCompletion(
            openedPath.future,
            () => openedPath.isCompleted,
            description: 'onOpenFilePath after tapping Open hooks.json',
          );
          await tester.pumpAndSettle();
          expect(openedPath.isCompleted, isTrue);
          expect(await openedPath.future, endsWith('hooks.json'));

          // External atomic replacement of user hooks.json auto-updates UI
          // without clicking Reload.
          final externalRuleLoaded = Completer<void>();
          void onHotReload() {
            if (!externalRuleLoaded.isCompleted &&
                hooksService.userRules.any(
                  (r) => r.name == 'Hot Watched Hook',
                )) {
              externalRuleLoaded.complete();
            }
          }

          hooksService.addListener(onHotReload);
          try {
            await tester.runAsync(() async {
              final tmpHooks = File(p.join(tmpDir.path, 'hooks.json.ext.tmp'));
              tmpHooks.writeAsStringSync(
                jsonEncode(<String, Object?>{
                  'schemaVersion': 1,
                  'hooks': <Object?>[
                    <String, Object?>{
                      'id': 'hot-watched-hook',
                      'name': 'Hot Watched Hook',
                      'type': 'http',
                      'events': <String>['after_turn'],
                      'url': 'https://hooks.example.com/hot',
                    },
                  ],
                }),
              );
              tmpHooks.renameSync(p.join(tmpDir.path, 'hooks.json'));
            });
            await waitForCompletion(
              externalRuleLoaded.future,
              () => externalRuleLoaded.isCompleted,
              description: 'hot-watch reload updating HooksSettingsTab',
            );
            await tester.pumpAndSettle();
            expect(find.text('Hot Watched Hook'), findsOneWidget);
          } finally {
            hooksService.removeListener(onHotReload);
          }

          // Manual Reload button remains functional as fallback.
          final reloadCompleted = Completer<void>();
          nextHooksChanged = reloadCompleted;
          final reloadButton = find.text('Reload');
          expect(reloadButton, findsOneWidget);
          await tester.ensureVisible(reloadButton);
          await tester.tap(reloadButton);
          await waitForCompletion(
            reloadCompleted.future,
            () => reloadCompleted.isCompleted,
            description: 'onHooksChanged after tapping manual Reload',
          );
          await tester.pumpAndSettle();
          expect(
            find.text('Reloaded hooks.json configuration.'),
            findsOneWidget,
          );
        },
        zoneSpecification: ZoneSpecification(
          scheduleMicrotask: (self, parent, zone, fn) {
            parent.scheduleMicrotask(zone, fn);
            onFakeAsyncMicrotask?.call();
          },
        ),
      );
    },
  );
}
