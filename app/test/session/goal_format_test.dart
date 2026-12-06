import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/session/goal_format.dart';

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
}
