import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/glow_layer.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/transcript/widgets/compaction_divider.dart';

Widget _wrapDivider(CompactionEntry entry) => MaterialApp(
  theme: buildPolyglotTheme(brightness: Brightness.dark, accentId: 'supernova'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(
    body: PolyglotWindowScope(
      isWindowFocused: true,
      glowEnabled: false,
      fileIconThemeId: 'catppuccin',
      accentId: 'supernova',
      child: Center(
        child: SizedBox(
          width: 720,
          child: CompactionBoundaryDivider(entry: entry),
        ),
      ),
    ),
  ),
);

void main() {
  group('CompactionBoundaryDivider', () {
    testWidgets('renders failure error reason visibly on failed compaction', (
      tester,
    ) async {
      final entry = CompactionEntry(
        id: 'cmp-fail-1',
        timestamp: DateTime.utc(2026, 12, 27, 18),
        status: CompactionStatus.failed,
        trigger: CompactionTrigger.auto,
        error: 'Timed out waiting for summary response from provider',
      );

      await tester.pumpWidget(_wrapDivider(entry));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Compaction failed'), findsOneWidget);
      expect(
        find.text('Timed out waiting for summary response from provider'),
        findsOneWidget,
      );
    });

    testWidgets(
      'keeps completed and in-progress compaction dividers clean without error text',
      (tester) async {
        final completed = CompactionEntry(
          id: 'cmp-ok-1',
          timestamp: DateTime.utc(2026, 12, 27, 18),
          status: CompactionStatus.completed,
          trigger: CompactionTrigger.manual,
          tokensBefore: 120000,
          tokensAfter: 18000,
          summary: 'Compacted earlier turns cleanly.',
          error: 'stale error ignored on completed entry',
        );

        await tester.pumpWidget(_wrapDivider(completed));
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.text('Context compacted'), findsOneWidget);
        expect(
          find.text('stale error ignored on completed entry'),
          findsNothing,
        );

        final running = CompactionEntry(
          id: 'cmp-run-1',
          timestamp: DateTime.utc(2026, 12, 27, 18),
          status: CompactionStatus.inProgress,
          trigger: CompactionTrigger.auto,
          tokensBefore: 120000,
        );

        await tester.pumpWidget(_wrapDivider(running));
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.text('Compacting context…'), findsOneWidget);
      },
    );
  });
}
