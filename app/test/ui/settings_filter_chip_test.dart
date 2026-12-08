import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/settings/settings_primitives.dart';

void main() {
  Widget wrapInTheme(Widget child) => MaterialApp(
    theme: buildPolyglotTheme(
      brightness: Brightness.dark,
      accentId: 'supernova',
    ),
    home: Scaffold(body: child),
  );

  testWidgets(
    'SettingsFilterChip ellipsizes long labels inside a bounded Wrap without RenderFlex overflow while short chips shrink-wrap',
    (tester) async {
      const longWindowTitle =
          'chrome: Very Long Browser Window Title With Many Segments — '
          'Repository Pull Request Review #12345 — Google Chrome';
      var removed = false;

      await tester.pumpWidget(
        wrapInTheme(
          SizedBox(
            width: 320,
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                const SettingsFilterChip(label: 'Built-in'),
                SettingsFilterChip(
                  label: longWindowTitle,
                  tooltip: longWindowTitle,
                  mono: true,
                  leading: const Icon(Icons.window_rounded, size: 12),
                  onRemove: () => removed = true,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);

      final shortChip = find.widgetWithText(SettingsFilterChip, 'Built-in');
      final longChip = find.widgetWithText(SettingsFilterChip, longWindowTitle);
      expect(shortChip, findsOneWidget);
      expect(longChip, findsOneWidget);

      // Short chip stays compact instead of stretching to the full 320px width.
      expect(tester.getSize(shortChip).width, lessThan(150));
      // Long chip fits strictly within the 320px Wrap constraint.
      expect(tester.getSize(longChip).width, lessThanOrEqualTo(320));
      expect(
        find.descendant(of: longChip, matching: find.byType(Tooltip)),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Tooltip>(
              find.descendant(of: longChip, matching: find.byType(Tooltip)),
            )
            .message,
        longWindowTitle,
      );

      final textWidget = tester.widget<Text>(find.text(longWindowTitle));
      expect(textWidget.maxLines, 1);
      expect(textWidget.overflow, TextOverflow.ellipsis);

      // Remove button remains interactive even when the label is truncated.
      await tester.tap(
        find.descendant(of: longChip, matching: find.byType(Icon).last),
      );
      await tester.pumpAndSettle();
      expect(removed, isTrue);
    },
  );
}
