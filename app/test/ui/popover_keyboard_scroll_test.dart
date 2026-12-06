import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/services/workspace_file_indexer.dart';
import 'package:polyglot/session/slash_command_catalog.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/composer_overlays.dart';

void main() {
  group('Composer popovers scroll to follow keyboard selection', () {
    testWidgets('WorkspaceMentionPopover keeps selectedIndex scrolled in view', (
      tester,
    ) async {
      final items = List.generate(
        14,
        (i) => WorkspaceContextItem(
          absolutePath: '/workspace/dir_$i',
          relativePath: 'dir_$i/',
          name: 'dir_$i/',
          parentDir: 'workspace/',
          isDirectory: true,
        ),
      );

      final selected = ValueNotifier<int>(0);
      addTearDown(selected.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'orbit',
          ),
          home: Scaffold(
            body: Center(
              child: ValueListenableBuilder<int>(
                valueListenable: selected,
                builder: (context, idx, _) => WorkspaceMentionPopover(
                  query: '',
                  items: items,
                  selectedIndex: idx,
                  isLoading: false,
                  onSelect: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      ScrollableState scrollable() =>
          tester.state<ScrollableState>(find.byType(Scrollable));

      expect(scrollable().position.pixels, 0.0);
      expect(scrollable().position.maxScrollExtent, greaterThan(0.0));

      // Step down past the visible viewport (maxHeight 248 -> ~6 visible rows).
      for (var i = 1; i <= 10; i++) {
        selected.value = i;
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(scrollable().position.pixels, greaterThan(0.0));
      expect(find.text('dir_10/'), findsOneWidget);

      // Wrap back to index 0 -> scrolls flush to top.
      selected.value = 0;
      await tester.pumpAndSettle();
      expect(scrollable().position.pixels, 0.0);
      expect(find.text('dir_0/'), findsOneWidget);

      // Wrap upward from 0 to last item (13) -> scrolls to bottom so dir_13/ is visible.
      selected.value = items.length - 1;
      await tester.pumpAndSettle();
      expect(
        scrollable().position.pixels,
        closeTo(scrollable().position.maxScrollExtent, 0.5),
      );
      expect(find.text('dir_13/'), findsOneWidget);
    });

    testWidgets('SlashCommandPopover keeps selectedIndex scrolled in view', (
      tester,
    ) async {
      final commands = List.generate(
        14,
        (i) => AvailableCommand(
          name: 'cmd_$i',
          description: 'Run command number $i',
        ),
      );
      final catalog = SlashCommandCatalog.build(
        query: '',
        providerKind: AgentProviderKind.codex,
        providerName: 'Codex',
        advertisedCommands: commands,
      );
      final lastIdx = catalog.entries.length - 1;
      final lastCmdLabel = '/${catalog.entries[lastIdx].name}';

      final selected = ValueNotifier<int>(0);
      addTearDown(selected.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'orbit',
          ),
          home: Scaffold(
            body: Center(
              child: ValueListenableBuilder<int>(
                valueListenable: selected,
                builder: (context, idx, _) => SlashCommandPopover(
                  catalog: catalog,
                  selectedIndex: idx,
                  providerKind: AgentProviderKind.codex,
                  providerName: 'Codex',
                  onSelect: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      ScrollableState scrollable() =>
          tester.state<ScrollableState>(find.byType(Scrollable));

      expect(scrollable().position.pixels, 0.0);

      // Jump down to the bottom item -> must scroll so it is visible.
      selected.value = lastIdx;
      await tester.pumpAndSettle();
      expect(scrollable().position.pixels, greaterThan(0.0));
      expect(find.text(lastCmdLabel), findsOneWidget);

      // Jump back to index 0 -> must scroll back to top.
      selected.value = 0;
      await tester.pumpAndSettle();
      expect(scrollable().position.pixels, 0.0);
      expect(find.text('/cmd_0'), findsOneWidget);
    });

    testWidgets(
      'SlashCommandPopover ellipsizes long Grok inputHint and names without overflow',
      (tester) async {
        const commands = [
          AvailableCommand(
            name: 'execute-plan',
            description: 'Execute a multi-step engineering plan with parallel workers',
            inputHint:
                '<design-doc-path> [--effort N] [--concurrency N] [--dry-run] [--resume] [--branch <name>]',
          ),
          AvailableCommand(
            name: 'very-long-custom-skill-command-name-that-would-overflow',
            description: 'Runs a very long custom skill',
            inputHint: '<target-file> [--strict] [--verbose] [--format json]',
          ),
          AvailableCommand(
            name: 'design',
            description: '',
            inputHint:
                '<description of what to design> [--publish] [--template architecture] [--output path]',
          ),
        ];

        final catalog = SlashCommandCatalog.build(
          query: '',
          providerKind: AgentProviderKind.grok,
          providerName: 'Grok',
          advertisedCommands: commands,
        );

        for (final width in [520.0, 280.0]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildPolyglotTheme(
                brightness: Brightness.light,
                accentId: 'orbit',
              ),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: width,
                    child: SlashCommandPopover(
                      catalog: catalog,
                      selectedIndex: 0,
                      providerKind: AgentProviderKind.grok,
                      providerName: 'Grok',
                      onSelect: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('/execute-plan'), findsOneWidget);
        }
      },
    );
  });
}
