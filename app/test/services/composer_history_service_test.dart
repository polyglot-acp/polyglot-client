import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/composer_history_service.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/composer_bar.dart';
import 'package:polyglot/ui/features/composer/composer_overlays.dart';
import 'package:polyglot/ui/features/composer/markdown_text_controller.dart';

void main() {
  group('ComposerHistoryService unit tests', () {
    test('records, deduplicates newest-first, caps length, and persists to disk', () async {
      final tempDir = await Directory.systemTemp.createTemp('polyglot_hist_');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });
      final filePath = p.join(tempDir.path, 'input_history.json');

      final service = ComposerHistoryService(
        storageFilePath: filePath,
        maxEntries: 3,
        loadOsShellHistory: false,
      );
      addTearDown(service.dispose);

      service.record('first prompt');
      service.record('git status', kind: ComposerHistoryKind.shellAgentAware);
      service.record('second prompt');
      // Re-recording moves entry to index 0 without duplicates.
      service.record('first prompt');
      // Fourth unique entry evicts oldest (`git status`).
      service.record('ls -la', kind: ComposerHistoryKind.shellLocalOnly);

      expect(
        service.entries.map((e) => (e.text, e.kind)).toList(),
        const [
          ('ls -la', ComposerHistoryKind.shellLocalOnly),
          ('first prompt', ComposerHistoryKind.prompt),
          ('second prompt', ComposerHistoryKind.prompt),
        ],
      );

      await service.flush();
      final restored = ComposerHistoryService(
        storageFilePath: filePath,
        maxEntries: 3,
        loadOsShellHistory: false,
      );
      addTearDown(restored.dispose);
      await restored.load();

      expect(restored.entries, service.entries);
    });

    test('parses zsh extended history, metafied UTF-8 bytes, multiline lines, and Windows PSReadLine history', () async {
      final tempDir = await Directory.systemTemp.createTemp('polyglot_oshist_');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });

      // Construct zsh metafied UTF-8 line (`echo 你好`).
      final rawUtf8 = utf8.encode(': 1700000001:0;echo 你好\n');
      final metafied = <int>[];
      for (final b in rawUtf8) {
        if (b >= 0x83 && b <= 0xA2) {
          metafied
            ..add(0x83)
            ..add(b ^ 0x20);
        } else {
          metafied.add(b);
        }
      }
      final zshFile = File(p.join(tempDir.path, '.zsh_history'));
      await zshFile.writeAsBytes([
        ...metafied,
        ...utf8.encode(': 1700000002:0;git log\\\n--oneline\n'),
        ...utf8.encode(': 1700000003:0;git status\n'),
      ]);

      final unixHistory = ComposerHistoryService(
        loadOsShellHistory: true,
        isWindowsOverride: false,
        osShellHistoryFileOverride: zshFile.path,
      );
      addTearDown(unixHistory.dispose);
      unixHistory.record('explain this diff');
      unixHistory.record('flutter test', kind: ComposerHistoryKind.shellAgentAware);

      final shellOnly = unixHistory.entriesForNavigation(shellOnly: true);
      expect(
        shellOnly.map((e) => e.text).toList(),
        const [
          'flutter test',
          'git status',
          'git log\n--oneline',
          'echo 你好',
        ],
      );

      // Windows PSReadLine ConsoleHost_history.txt support.
      final psDir = Directory(
        p.join(
          tempDir.path,
          'Microsoft',
          'Windows',
          'PowerShell',
          'PSReadLine',
        ),
      );
      await psDir.create(recursive: true);
      await File(p.join(psDir.path, 'ConsoleHost_history.txt')).writeAsString(
        'dir\ngit status\nflutter analyze\n',
      );
      final winHistory = ComposerHistoryService(
        loadOsShellHistory: true,
        isWindowsOverride: true,
        environmentOverride: {'APPDATA': tempDir.path},
      );
      addTearDown(winHistory.dispose);
      final winShell = winHistory.entriesForNavigation(shellOnly: true);
      expect(
        winShell.map((e) => e.text).toList(),
        const ['flutter analyze', 'git status', 'dir'],
      );
    });
  });

  group('ComposerBar Up/Down terminal-style input history widget tests', () {
    testWidgets(
      'Up/Down cycles unified composer history (normal, multiline, slash, ! and !! shell), preserves draft, and avoids stealing multiline cursor edits',
      (tester) async {
        final ctrl = MarkdownTextEditingController();
        final focusNode = FocusNode();
        final history = ComposerHistoryService(
          loadOsShellHistory: false,
          initialEntries: const [
            ComposerHistoryEntry(
              text: 'line one\nline two',
              kind: ComposerHistoryKind.prompt,
            ),
            ComposerHistoryEntry(
              text: 'git status',
              kind: ComposerHistoryKind.shellAgentAware,
            ),
            ComposerHistoryEntry(
              text: '/help check',
              kind: ComposerHistoryKind.prompt,
            ),
            ComposerHistoryEntry(
              text: 'first question',
              kind: ComposerHistoryKind.prompt,
            ),
          ],
        );
        addTearDown(ctrl.dispose);
        addTearDown(focusNode.dispose);
        addTearDown(history.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 680,
                  child: ComposerBar(
                    controller: ctrl,
                    focusNode: focusNode,
                    heroMode: false,
                    agentId: 'agy',
                    agentName: 'Antigravity',
                    providerKind: AgentProviderKind.antigravity,
                    isAgentReady: true,
                    isBusy: false,
                    workspacePath: '',
                    recentWorkspaces: const [],
                    onSubmit: (_, _) {},
                    onStop: () {},
                    onRunShellCommand: (_, {required sharedWithAgent}) {},
                    inputHistory: history,
                  ),
                ),
              ),
            ),
          ),
        );

        final tfFinder = find.byType(TextField);
        await tester.tap(tfFinder);
        await tester.pump();

        // Start typing a draft, then press Up to browse history.
        await tester.enterText(tfFinder, 'my unsent draft');
        await tester.pump();

        // 1st Up -> multiline prompt (`line one\nline two`).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(ctrl.text, 'line one\nline two');
        expect(find.text('! Shell'), findsNothing);

        // 2nd Up immediately skims past the multiline prompt -> `! git status` (activates shell mode!).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(ctrl.text, 'git status');
        expect(find.text('! Shell'), findsOneWidget);

        // 3rd Up -> `/help check` (exits shell mode, does NOT hijack Up with SlashCommandPopover).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(ctrl.text, '/help check');
        expect(find.text('! Shell'), findsNothing);
        expect(find.byType(SlashCommandPopover), findsNothing);

        // 4th Up -> `first question` (oldest item).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(ctrl.text, 'first question');

        // Down walks forward back to `/help check` -> `! git status` -> `line one\nline two` -> restores draft!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(ctrl.text, '/help check');

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(ctrl.text, 'git status');
        expect(find.text('! Shell'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(ctrl.text, 'line one\nline two');
        expect(find.text('! Shell'), findsNothing);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(ctrl.text, 'my unsent draft');
        expect(find.text('! Shell'), findsNothing);

        // Multiline draft with cursor on line 2: Up must NOT hijack into history.
        ctrl.value = const TextEditingValue(
          text: 'draft line 1\ndraft line 2',
          selection: TextSelection.collapsed(offset: 25),
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(ctrl.text, 'draft line 1\ndraft line 2');
      },
    );

    testWidgets(
      'Up/Down inside explicit ! shell mode filters to shell commands only and restores partial shell draft',
      (tester) async {
        final ctrl = MarkdownTextEditingController();
        final focusNode = FocusNode();
        final history = ComposerHistoryService(
          loadOsShellHistory: false,
          initialEntries: const [
            ComposerHistoryEntry(
              text: 'normal chat message',
              kind: ComposerHistoryKind.prompt,
            ),
            ComposerHistoryEntry(
              text: 'git diff --stat',
              kind: ComposerHistoryKind.shellAgentAware,
            ),
            ComposerHistoryEntry(
              text: 'ls -lh',
              kind: ComposerHistoryKind.shellLocalOnly,
            ),
          ],
        );
        addTearDown(ctrl.dispose);
        addTearDown(focusNode.dispose);
        addTearDown(history.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 680,
                  child: ComposerBar(
                    controller: ctrl,
                    focusNode: focusNode,
                    heroMode: false,
                    agentId: 'agy',
                    agentName: 'Antigravity',
                    providerKind: AgentProviderKind.antigravity,
                    isAgentReady: true,
                    isBusy: false,
                    workspacePath: '',
                    recentWorkspaces: const [],
                    onSubmit: (_, _) {},
                    onStop: () {},
                    onRunShellCommand: (_, {required sharedWithAgent}) {},
                    inputHistory: history,
                  ),
                ),
              ),
            ),
          ),
        );

        final tfFinder = find.byType(TextField);
        await tester.tap(tfFinder);
        await tester.pump();

        // Enter `!` shell mode and type a partial command.
        await tester.enterText(tfFinder, '!');
        await tester.pumpAndSettle();
        await tester.enterText(tfFinder, 'ec');
        await tester.pump();

        // Up skips `normal chat message` and jumps straight to `git diff --stat`.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(ctrl.text, 'git diff --stat');
        expect(find.text('! Shell'), findsOneWidget);

        // Next Up -> `ls -lh` (`!! Local shell`).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(ctrl.text, 'ls -lh');
        expect(find.text('!! Local shell'), findsOneWidget);

        // Down twice restores `ec` in `! Shell` mode.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(ctrl.text, 'git diff --stat');

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(ctrl.text, 'ec');
        expect(find.text('! Shell'), findsOneWidget);
      },
    );
  });
}
