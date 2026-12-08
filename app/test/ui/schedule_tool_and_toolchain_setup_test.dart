import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/computer_use_engine.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/built_in_browser_service.dart';
import 'package:polyglot/services/computer_use_service.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/settings/browser_settings_tab.dart';
import 'package:polyglot/ui/features/settings/computer_use_settings_tab.dart';
import 'package:polyglot/ui/features/transcript/tool_call_row.dart';

final class _NullProcessRunner implements ProcessRunner {
  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => null;

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '{"uia":true,"cert":false}', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

void main() {
  Widget wrapTheme(Widget child) => MaterialApp(
    theme: buildPolyglotTheme(
      brightness: Brightness.dark,
      accentId: 'supernova',
    ),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  group('Dedicated schedule tool call UI', () {
    testWidgets(
      'renders one-shot agy schedule with TIMER badge, summary, cancel pill, and structured wakeup prompt card',
      (tester) async {
        final entry = ToolCallEntry(
          id: 'tc-1',
          toolCallId: 'call-sched-1',
          title: 'Run schedule',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{
            'DurationSeconds': 15,
            'Prompt': 'Check if the user has finished logging into Figma.',
            'TimerCondition': 'any',
          },
          timestamp: DateTime(2026, 12, 8),
        );

        await tester.pumpWidget(
          wrapTheme(
            ToolCallRow(entry: entry, workspacePath: r'C:\repo'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('TIMER'), findsOneWidget);
        expect(find.text('OTHER'), findsNothing);
        expect(find.text('CANCEL ON REPLY'), findsOneWidget);
        expect(
          find.text('15s · Check if the user has finished logging into Figma.'),
          findsOneWidget,
        );

        // Tap row to expand structured schedule card.
        await tester.tap(find.text('TIMER'));
        await tester.pumpAndSettle();

        expect(find.text('One-shot timer · 15s'), findsOneWidget);
        expect(find.text('cancel on message'), findsOneWidget);
        expect(find.text('WAKEUP PROMPT'), findsOneWidget);
        expect(
          find.text('Check if the user has finished logging into Figma.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'renders recurring cron agy schedule with CRON badge, DAEMON pill, and metadata chips',
      (tester) async {
        final entry = ToolCallEntry(
          id: 'tc-2',
          toolCallId: 'call-sched-2',
          title: 'Run schedule',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{
            'CronExpression': '*/5 * * * *',
            'Prompt': 'Check CI status on PR #29',
            'IsDaemon': true,
            'ExactTiming': true,
            'MaxIterations': 10,
          },
          timestamp: DateTime(2026, 12, 8),
        );

        await tester.pumpWidget(
          wrapTheme(
            ToolCallRow(entry: entry, workspacePath: r'C:\repo'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('CRON'), findsOneWidget);
        expect(find.text('DAEMON'), findsOneWidget);
        expect(
          find.text('*/5 * * * * · Check CI status on PR #29'),
          findsOneWidget,
        );

        await tester.tap(find.text('CRON'));
        await tester.pumpAndSettle();

        expect(find.text('Recurring cron · */5 * * * *'), findsOneWidget);
        expect(find.text('daemon'), findsOneWidget);
        expect(find.text('exact timing'), findsOneWidget);
        expect(find.text('max 10 runs'), findsOneWidget);
      },
    );
  });

  group('One-click Ask Agent toolchain setup shortcuts (with Copy preserved)', () {
    testWidgets(
      'ComputerUseSettingsTab shows Ask Agent alongside Copy Install for missing toolchains and prefills composer prompt',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('pg_cu_ask_agent_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final runner = _NullProcessRunner();
        final cuService = ComputerUseService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          processRunner: runner,
          engine: ComputerUseEngine(
            processRunner: runner,
            platformOverride: 'windows',
            windowsHelperPathOverride: p.join(tmp.path, 'none.exe'),
          ),
          isMacOverride: false,
        );
        addTearDown(cuService.dispose);

        String? draftedPrompt;
        String? copiedClipboard;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                copiedClipboard =
                    (call.arguments as Map<Object?, Object?>)['text']
                        as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        await tester.pumpWidget(
          wrapTheme(
            ComputerUseSettingsTab(
              settingsService: settingsService,
              computerUseService: cuService,
              onDraftAgentPrompt: (p) => draftedPrompt = p,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Both Ask Agent AND preserved Copy Install are present for Terminator.
        final askTerminator = find.byKey(
          const ValueKey<String>('ask-agent-install-terminator'),
        );
        final copyTerminator = find.byKey(
          const ValueKey<String>('copy-install-terminator'),
        );
        expect(askTerminator, findsOneWidget);
        expect(copyTerminator, findsOneWidget);

        // Tapping Copy Install still copies the command to clipboard.
        await tester.ensureVisible(copyTerminator);
        await tester.tap(copyTerminator);
        await tester.pumpAndSettle();
        expect(copiedClipboard, isNotNull);
        expect(copiedClipboard, contains('terminator'));

        // Tapping Ask Agent prefills the ready-to-send prompt.
        await tester.ensureVisible(askTerminator);
        await tester.tap(askTerminator);
        await tester.pumpAndSettle();
        expect(draftedPrompt, isNotNull);
        expect(draftedPrompt, contains('Terminator'));
        expect(draftedPrompt, contains('Windows'));
      },
    );

    testWidgets(
      'BrowserSettingsTab shows Ask Agent to Set Up alongside Copy Install Command when Node.js is missing for Playwright MCP',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('pg_br_ask_agent_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        await settingsService.setBrowserMcpEnabled(true);
        await settingsService.setBrowserMcpProvider(
          BrowserMcpProvider.playwrightMcp,
        );

        final browserService = BuiltInBrowserService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          processRunner: _NullProcessRunner(),
        );
        addTearDown(browserService.dispose);
        await browserService.checkNpxAvailability();

        String? draftedPrompt;
        await tester.pumpWidget(
          wrapTheme(
            BrowserSettingsTab(
              settingsService: settingsService,
              browserService: browserService,
              onDraftAgentPrompt: (p) => draftedPrompt = p,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final askNode = find.byKey(
          const ValueKey<String>('ask-agent-install-node'),
        );
        final copyNode = find.byKey(
          const ValueKey<String>('copy-install-node'),
        );
        expect(askNode, findsOneWidget);
        expect(copyNode, findsOneWidget);

        await tester.ensureVisible(askNode);
        await tester.tap(askNode);
        await tester.pumpAndSettle();

        expect(draftedPrompt, isNotNull);
        expect(draftedPrompt, contains('Node.js'));
        expect(draftedPrompt, contains('@playwright/mcp'));
      },
    );
  });
}
