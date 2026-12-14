import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/computer_use_engine.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/polyglot_db.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/built_in_browser_service.dart';
import 'package:polyglot/services/computer_use_service.dart';
import 'package:polyglot/services/web_chip_yaml_plugin.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/prompt_queue_tray.dart';
import 'package:polyglot/ui/features/settings/settings_dialog.dart';
import 'package:polyglot/ui/features/transcript/tool_call_row.dart';
import 'package:polyglot/ui/shell/project_folder_dialog.dart';

final class _NoopProcessRunner implements ProcessRunner {
  const _NoopProcessRunner();

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => null;

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

void main() {
  group('ARB localization completeness & parity', () {
    test('app_en.arb and app_zh.arb have 100% key and placeholder parity', () {
      final enFile = File(p.join('lib', 'l10n', 'app_en.arb'));
      final zhFile = File(p.join('lib', 'l10n', 'app_zh.arb'));
      expect(enFile.existsSync(), isTrue);
      expect(zhFile.existsSync(), isTrue);

      final enMap = jsonDecode(enFile.readAsStringSync()) as Map<String, Object?>;
      final zhMap = jsonDecode(zhFile.readAsStringSync()) as Map<String, Object?>;

      final enKeys = enMap.keys.where((k) => !k.startsWith('@')).toSet();
      final zhKeys = zhMap.keys.where((k) => !k.startsWith('@')).toSet();

      expect(
        enKeys.difference(zhKeys),
        isEmpty,
        reason: 'Keys present in app_en.arb but missing from app_zh.arb',
      );
      expect(
        zhKeys.difference(enKeys),
        isEmpty,
        reason: 'Keys present in app_zh.arb but missing from app_en.arb',
      );

      final placeholderRe = RegExp(r'\{([a-zA-Z0-9_]+)\}');
      for (final key in enKeys) {
        final enVal = enMap[key] as String;
        final zhVal = zhMap[key] as String;
        expect(enVal.trim(), isNotEmpty, reason: 'Empty English value for $key');
        expect(zhVal.trim(), isNotEmpty, reason: 'Empty Chinese value for $key');

        final enPlaceholders = placeholderRe
            .allMatches(enVal)
            .map((m) => m.group(1)!)
            .toSet();
        final zhPlaceholders = placeholderRe
            .allMatches(zhVal)
            .map((m) => m.group(1)!)
            .toSet();
        expect(
          zhPlaceholders,
          equals(enPlaceholders),
          reason: 'Placeholder mismatch for key "$key"',
        );

        if (enPlaceholders.isNotEmpty) {
          final meta = enMap['@$key'] as Map<String, Object?>?;
          final declared =
              (meta?['placeholders'] as Map<String, Object?>?)?.keys.toSet() ??
              const <String>{};
          expect(
            declared,
            equals(enPlaceholders),
            reason: 'Missing @metadata placeholder declaration for "$key"',
          );
        }
      }
    });
  });

  group('Simplified Chinese (zh) widget localization coverage', () {
    Widget wrapZh(Widget child) => MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: buildPolyglotTheme(
        brightness: Brightness.dark,
        accentId: 'supernova',
      ),
      home: Scaffold(body: child),
    );

    testWidgets(
      'SettingsDialog renders Simplified Chinese across Agents, Network, Web Chips, Browser, Computer Use, and Workspace tabs',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tmp = Directory.systemTemp.createTempSync('polyglot_i18n_test_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final db = PolyglotDatabase.inMemory();
        const runner = _NoopProcessRunner();
        final registry = AgentRegistry(
          settingsService: settingsService,
          database: db,
          processRunner: runner,
        );
        final paths = AppPaths(appDataDir: tmp.path);
        final browserService = BuiltInBrowserService(
          settingsService: settingsService,
          paths: paths,
        );
        final cuService = ComputerUseService(
          settingsService: settingsService,
          paths: paths,
          processRunner: runner,
          engine: ComputerUseEngine(
            processRunner: runner,
            platformOverride: 'windows',
            windowsHelperPathOverride: p.join(tmp.path, 'none.exe'),
          ),
          isMacOverride: false,
        );
        final yamlManager = WebChipYamlPluginManager(
          pluginsDirPath: p.join(tmp.path, 'web-chips'),
        );
        addTearDown(() {
          yamlManager.dispose();
          cuService.dispose();
          browserService.dispose();
          registry.dispose();
          settingsService.dispose();
          db.close();
        });

        // 1. Agents tab (Session Defaults & nav rail)
        await tester.pumpWidget(
          wrapZh(
            SettingsDialog(
              settingsService: settingsService,
              agentRegistry: registry,
              browserService: browserService,
              computerUseService: cuService,
              webChipYamlPluginManager: yamlManager,
              initialTab: SettingsTab.agents,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('常规'), findsOneWidget);
        expect(find.text('集成与扩展'), findsOneWidget);
        expect(find.text('网络'), findsOneWidget);
        expect(find.text('网页卡片'), findsOneWidget);
        expect(find.text('浏览器'), findsOneWidget);
        expect(find.text('桌面操控'), findsOneWidget);
        expect(find.text('默认审批与思考级别'), findsOneWidget);
        expect(find.text('跳过权限确认'), findsOneWidget);

        // 2. Network tab
        await tester.tap(find.text('网络'));
        await tester.pumpAndSettle();
        expect(find.text('网络与代理'), findsOneWidget);
        expect(find.text('应用代理'), findsOneWidget);
        expect(find.text('代理路由模式'), findsOneWidget);
        expect(find.text('跟随环境'), findsOneWidget);
        expect(find.text('自定义代理'), findsOneWidget);
        expect(find.text('强制直连'), findsOneWidget);
        expect(find.text('浏览器代理与直连白名单'), findsOneWidget);

        // 3. Web Chips tab
        await tester.tap(find.text('网页卡片'));
        await tester.pumpAndSettle();
        expect(find.text('结构化网页卡片'), findsOneWidget);
        expect(find.text('热插拔样式插件'), findsOneWidget);
        expect(find.text('导入插件套件'), findsOneWidget);

        // 4. Browser tab
        await tester.tap(find.text('浏览器'));
        await tester.pumpAndSettle();
        expect(find.text('Polyglot 桌面浏览器'), findsOneWidget);
        expect(find.text('允许 AI 浏览网页'), findsOneWidget);
        expect(find.text('Edge 与 Chrome 集成'), findsOneWidget);

        // 5. Computer Use tab (enable to exercise expanded safety & privacy cards)
        await settingsService.setComputerUseEnabled(true);
        await tester.tap(find.text('桌面操控'));
        await tester.pumpAndSettle();
        expect(find.text('允许对话 Agent 操控桌面'), findsOneWidget);
        expect(find.text('始终由你掌控'), findsOneWidget);
        expect(find.text('禁止 Agent 接触的应用'), findsOneWidget);

        // 6. Workspace tab (Prompt Queue + External Editor)
        await tester.tap(find.text('工作区'));
        await tester.pumpAndSettle();
        expect(find.text('提示词队列与即时发送'), findsOneWidget);
        expect(find.text('重启后保留排队中的提示词'), findsOneWidget);
        expect(find.text('外部编辑器'), findsAtLeastNWidgets(1));
      },
    );

    testWidgets(
      'PromptQueueTray, Schedule ToolCallRow, and ProjectFolderDialog render Simplified Chinese',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_i18n_ui_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final workspaceService = WorkspaceService(
          settingsService: settingsService,
        );
        addTearDown(() {
          workspaceService.dispose();
          settingsService.dispose();
        });

        final scheduleEntry = ToolCallEntry(
          id: 'tc-zh-1',
          toolCallId: 'call-zh-sched-1',
          title: 'Run schedule',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{
            'DurationSeconds': 30,
            'Prompt': '检查构建是否通过',
            'TimerCondition': 'any',
          },
          timestamp: DateTime(2026, 12, 8),
        );

        await tester.pumpWidget(
          wrapZh(
            SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  PromptQueueTray(
                    items: [
                      QueuedPromptItem(
                        id: 'q1',
                        text: '继续执行下一步',
                        createdAt: DateTime(2026, 12, 8),
                      ),
                    ],
                    isPaused: true,
                    pauseReason: PromptQueuePauseReason.error,
                    isBlockedByPendingPrompt: false,
                    onEditItem: (_) {},
                    onRemoveItem: (_) {},
                    onReorderItem: (_, _) {},
                    onPromoteItem: (_) {},
                    onClearAll: () {},
                    onPauseQueue: () {},
                    onResumeQueue: () {},
                  ),
                  ToolCallRow(entry: scheduleEntry, workspacePath: tmp.path),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('队列中（1）'), findsOneWidget);
        expect(find.text('已暂停 · 当前轮出错'), findsOneWidget);
        expect(find.text('恢复队列'), findsOneWidget);
        expect(find.text('计时'), findsOneWidget);
        expect(find.text('收到回复即取消'), findsOneWidget);

        await tester.tap(find.text('计时'));
        await tester.pumpAndSettle();
        expect(find.text('唤醒提示词'), findsOneWidget);
        expect(find.text('一次性计时器 · 30s'), findsOneWidget);

        // Open ProjectFolderDialog under zh locale
        final ctx = tester.element(find.byType(Scaffold));
        final dialogFuture = ProjectFolderDialog.showAdd(
          ctx,
          workspaceService: workspaceService,
        );
        await tester.pumpAndSettle();
        expect(find.text('添加项目文件夹'), findsOneWidget);
        expect(find.text('添加项目'), findsOneWidget);
        Navigator.of(ctx).pop();
        await dialogFuture;
        await tester.pumpAndSettle();
      },
    );
  });
}
