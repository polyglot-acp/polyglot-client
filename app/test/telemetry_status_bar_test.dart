import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/shell/telemetry_status_bar.dart';

void main() {
  group('SessionUsage & CompactionEntry wire contract', () {
    test('roundtrips extended telemetry and compaction fields', () {
      const usage = SessionUsage(
        contextUsed: 105800,
        contextSize: 1048576,
        effectiveCompactLimit: 200000,
        costAmount: 0.42,
        costCurrency: 'USD',
        compactionInProgress: true,
        lastTurnUsage: TokenUsage(
          inputTokens: 17843,
          outputTokens: 117,
          cachedReadTokens: 13021,
          cachedWriteTokens: 0,
          thoughtTokens: 79,
          totalTokens: 30981,
        ),
        lastTurnTtftMs: 420,
        lastTurnGenerationMs: 1800,
        liveTps: 72.5,
        lastTurnTps: 68.0,
        lastTurnCacheHitRatio: 0.84,
        sessionCacheReadTokens: 90000,
        sessionPromptTokens: 100000,
        sessionCacheHitRatio: 0.9,
      );

      final decoded = SessionUsage.fromJson(usage.toJson());
      expect(decoded.contextUsed, 105800);
      expect(decoded.contextSize, 1048576);
      expect(decoded.effectiveCompactLimit, 200000);
      expect(decoded.effectiveDenominator, 200000);
      expect(decoded.hasEffectiveCompactLimit, isTrue);
      expect(decoded.compactionInProgress, isTrue);
      expect(decoded.displayTps, 72.5);
      expect(decoded.isLiveTpsEstimate, isTrue);
      expect(decoded.displayCacheHitRatio, 0.84);
      expect(decoded.lastTurnTtftMs, 420);
      expect(decoded.lastTurnGenerationMs, 1800);
      expect(decoded.sessionCacheHitRatio, 0.9);
    });

    test('HubSessionMapper roundtrips CompactionEntry', () {
      final entry = CompactionEntry(
        id: 'compact_1',
        timestamp: DateTime.utc(2026, 12, 19, 12, 0),
        status: CompactionStatus.completed,
        trigger: CompactionTrigger.auto,
        summary: 'Retained architecture decisions.',
        tokensBefore: 215000,
        tokensAfter: 32000,
      );
      final json = HubSessionMapper.entryToJson(entry);
      final parsed = HubSessionMapper.entryFromJson(json);
      expect(parsed, isA<CompactionEntry>());
      final c = parsed as CompactionEntry;
      expect(c.status, CompactionStatus.completed);
      expect(c.trigger, CompactionTrigger.auto);
      expect(c.summary, 'Retained architecture decisions.');
      expect(c.tokensBefore, 215000);
      expect(c.tokensAfter, 32000);
    });
  });

  group('TelemetryStatusBar widget', () {
    SessionSnapshot buildSnapshot(SessionUsage usage, {SessionStatus status = SessionStatus.idle}) =>
        SessionSnapshot(
          id: 'sess-1',
          agentProfileId: 'agy',
          workspacePath: '/workspace/demo-app',
          status: status,
          usage: usage,
        );

    Widget wrap(Widget child, {double width = 960}) => MaterialApp(
      theme: buildPolyglotTheme(
        brightness: Brightness.light,
        accentId: 'supernova',
      ),
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(width: width, child: child),
        ),
      ),
    );

    testWidgets('renders budget, cache, live TPS, compacting pill, and invokes compact', (
      tester,
    ) async {
      var compactTapped = 0;
      var usageTapped = 0;

      final snap = buildSnapshot(
        const SessionUsage(
          contextUsed: 105800,
          contextSize: 1048576,
          effectiveCompactLimit: 200000,
          liveTps: 72.5,
          lastTurnCacheHitRatio: 0.84,
        ),
      );

      await tester.pumpWidget(
        wrap(
          TelemetryStatusBar(
            session: snap,
            onCompact: () => compactTapped++,
            onOpenUsage: () => usageTapped++,
          ),
        ),
      );

      expect(find.text('demo-app'), findsOneWidget);
      expect(find.text('106k / 200k'), findsOneWidget);
      expect(find.text('Cache 84%'), findsOneWidget);
      expect(find.text('~72.5 tok/s'), findsOneWidget);
      expect(find.text('Compact'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('status-bar-compact-button')));
      expect(compactTapped, 1);

      await tester.tap(find.byKey(const ValueKey<String>('status-bar-context')));
      expect(usageTapped, 1);
    });

    testWidgets('shows -- for unreported cache and disables compact while compacting', (
      tester,
    ) async {
      var compactTapped = 0;
      final snap = buildSnapshot(
        const SessionUsage(
          contextUsed: 48000,
          contextSize: 1000000,
          compactionInProgress: true,
        ),
      );

      await tester.pumpWidget(
        wrap(
          TelemetryStatusBar(
            session: snap,
            onCompact: () => compactTapped++,
          ),
        ),
      );

      expect(find.byKey(const ValueKey<String>('status-bar-compacting')), findsOneWidget);
      expect(find.text('Cache --'), findsOneWidget);
      expect(find.text('-- tok/s'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('status-bar-compact-button')));
      expect(compactTapped, 0);
    });

    testWidgets('folds gracefully at narrow widths without overflow', (tester) async {
      final snap = buildSnapshot(
        const SessionUsage(
          contextUsed: 105800,
          contextSize: 1048576,
          effectiveCompactLimit: 200000,
          lastTurnTps: 68.0,
          lastTurnCacheHitRatio: 0.84,
        ),
      );

      await tester.pumpWidget(
        wrap(TelemetryStatusBar(session: snap, onCompact: () {}), width: 380),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Cache 84%'), findsNothing);
      expect(find.text('Compact'), findsOneWidget);
    });
  });
}
