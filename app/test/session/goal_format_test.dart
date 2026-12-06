import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/session/goal_format.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/composer_bar.dart';
import 'package:polyglot/ui/features/transcript/markdown_view.dart';

void main() {
  group('GoalPromptFormat', () {
    test('parses /goal tasks and detects bare /goal invocations', () {
      expect(GoalPromptFormat.parseGoalTask('/goal'), '');
      expect(GoalPromptFormat.isBareGoalCommand('/goal'), isTrue);
      expect(GoalPromptFormat.isBareGoalCommand('  /GOAL   '), isTrue);
      expect(
        GoalPromptFormat.parseGoalTask('/goal Fix all failing unit tests'),
        'Fix all failing unit tests',
      );
      expect(GoalPromptFormat.isBareGoalCommand('/goal Fix tests'), isFalse);
      expect(GoalPromptFormat.parseGoalTask('Hello world'), isNull);
    });

    test('strips HTML comments outside code blocks while preserving code examples', () {
      const sample =
          'Created `hello.txt` and verified it exists.\n\n'
          '<!-- GOAL_COMPLETE -->';
      expect(
        GoalPromptFormat.stripHtmlComments(sample),
        'Created `hello.txt` and verified it exists.',
      );

      const withCode =
          'Use `<!-- GOAL_COMPLETE -->` inside code:\n\n'
          '```html\n'
          '<!-- keep me -->\n'
          '<div>hi</div>\n'
          '```\n\n'
          '<!-- GOAL_CANCELLED -->';
      final stripped = GoalPromptFormat.stripHtmlComments(withCode);
      expect(stripped, contains('`<!-- GOAL_COMPLETE -->`'));
      expect(stripped, contains('<!-- keep me -->'));
      expect(stripped, isNot(contains('GOAL_CANCELLED')));
    });

    test('hides incomplete trailing goal comment marker during live streaming', () {
      expect(
        GoalPromptFormat.stripHtmlComments(
          'All checks passed.\n\n<!-- GOAL_COMP',
          hideTrailingPartialGoalMarker: true,
        ),
        'All checks passed.',
      );
      expect(
        GoalPromptFormat.stripHtmlComments(
          'All checks passed.\n\n<!-- GOAL_COMP',
          hideTrailingPartialGoalMarker: false,
        ),
        contains('<!-- GOAL_COMP'),
      );
    });

    test('detects GoalOutcome outside code blocks', () {
      expect(
        GoalPromptFormat.detectOutcome('Done.\n\n<!-- GOAL_COMPLETE -->'),
        GoalOutcome.completed,
      );
      expect(
        GoalPromptFormat.detectOutcome('Stopped.\n\n<!-- GOAL_CANCELLED -->'),
        GoalOutcome.cancelled,
      );
      expect(
        GoalPromptFormat.detectOutcome('Literal `<!-- GOAL_COMPLETE -->`'),
        isNull,
      );
      expect(
        GoalPromptFormat.detectOutcome('Normal answer without markers.'),
        isNull,
      );
    });
  });

  group('Goal UI integration', () {
    testWidgets('PolyglotMarkdownView hides GOAL_CANCELLED HTML comments', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'orbit',
          ),
          home: const Scaffold(
            body: PolyglotMarkdownView(
              data:
                  'You invoked `/goal` without specifying a task.\n\n<!-- GOAL_CANCELLED -->',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('GOAL_CANCELLED', findRichText: true),
        findsNothing,
      );
      expect(
        find.textContaining('without specifying a task', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets(
      'ComposerBar activates Goal mode from slash popover, blocks bare /goal, and submits /goal <task>',
      (tester) async {
        final controller = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(() {
          controller.dispose();
          focusNode.dispose();
        });

        String? submittedText;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.light,
              accentId: 'orbit',
            ),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 680,
                  child: ComposerBar(
                    controller: controller,
                    focusNode: focusNode,
                    heroMode: false,
                    agentId: 'agy',
                    agentName: 'Antigravity',
                    providerKind: AgentProviderKind.antigravity,
                    isAgentReady: true,
                    isBusy: false,
                    workspacePath: null,
                    recentWorkspaces: const [],
                    onSubmit: (text, _) => submittedText = text,
                    onStop: () {},
                    availableCommands: const [
                      AvailableCommand(
                        name: 'goal',
                        description:
                            'Run until the specified goal is completely finished.',
                      ),
                      AvailableCommand(
                        name: 'compact',
                        description: 'Compact the conversation now.',
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Typing '/' opens SlashCommandPopover with '<task>' argument hint for /goal
        await tester.tap(find.byType(TextField));
        await tester.enterText(find.byType(TextField), '/go');
        await tester.pumpAndSettle();

        expect(find.text('/goal'), findsOneWidget);
        expect(find.text('<task>'), findsOneWidget);

        // Clicking /goal activates Goal mode pill instead of leaving bare '/goal '
        await tester.tap(find.text('/goal'));
        await tester.pumpAndSettle();

        expect(find.text('Goal mode'), findsOneWidget);
        expect(controller.text, isEmpty);

        // Pressing Enter while empty in Goal mode does NOT send bare '/goal'
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(submittedText, isNull);

        // Typing a goal task and pressing Enter submits '/goal <task>' and clears Goal mode
        await tester.enterText(
          find.byType(TextField),
          'Fix all failing tests and verify release build',
        );
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(
          submittedText,
          '/goal Fix all failing tests and verify release build',
        );
        expect(find.text('Goal mode'), findsNothing);
      },
    );

    testWidgets('Typing "/goal " promotes automatically into Goal mode and Esc/close exits', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(() {
        controller.dispose();
        focusNode.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'orbit',
          ),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 680,
                child: ComposerBar(
                  controller: controller,
                  focusNode: focusNode,
                  heroMode: false,
                  agentId: 'agy',
                  agentName: 'Antigravity',
                  providerKind: AgentProviderKind.antigravity,
                  isAgentReady: true,
                  isBusy: false,
                  workspacePath: null,
                  recentWorkspaces: const [],
                  onSubmit: (_, _) {},
                  onStop: () {},
                  availableCommands: const [
                    AvailableCommand(
                      name: 'goal',
                      description:
                          'Run until the specified goal is completely finished.',
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(TextField));
      await tester.enterText(find.byType(TextField), '/goal ');
      await tester.pumpAndSettle();

      expect(find.text('Goal mode'), findsOneWidget);
      expect(controller.text, isEmpty);

      // Clicking close tooltip exits Goal mode cleanly
      await tester.tap(find.byTooltip('Exit Goal mode (Esc)'));
      await tester.pumpAndSettle();
      expect(find.text('Goal mode'), findsNothing);
    });
  });
}
