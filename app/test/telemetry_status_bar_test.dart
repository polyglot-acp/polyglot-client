import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/services/app_settings.dart';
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

    test('HubSessionMapper ignores title_update parroting referenced session title', () {
      final initial = SessionSnapshot(
        id: 'sess-new',
        title: 'Investigate compaction stall',
        agentProfileId: 'agy',
        workspacePath: '/tmp/acme/demo-app',
        entries: <TranscriptEntry>[
          UserPromptEntry(
            id: 'user_1',
            timestamp: DateTime.utc(2026, 12, 20, 1, 20),
            text: 'Investigate compaction stall',
            attachments: const <PromptAttachmentSummary>[
              PromptAttachmentSummary(
                kind: ComposerAttachmentKind.session,
                displayName: 'IaC Architecture Overhaul',
                sourceSessionId: 'sess-orig',
              ),
            ],
          ),
        ],
      );

      final parroted = HubSessionMapper.applyDeltaOps(initial, <Object?>[
        <String, Object?>{
          'op': 'title_update',
          'title': 'IaC Architecture Overhaul',
        },
      ]);
      expect(parroted.state.title, 'Investigate compaction stall');

      final distinct = HubSessionMapper.applyDeltaOps(initial, <Object?>[
        <String, Object?>{
          'op': 'title_update',
          'title': 'Compaction Stall Diagnosis',
        },
      ]);
      expect(distinct.state.title, 'Compaction Stall Diagnosis');
    });

    test(
      'per-model compaction policy isolates models and parses custom budgets',
      () {
        expect(ModelCompactionPolicy.parseCustomBudget('180k'), (
          tokens: 180000,
          percent: null,
        ));
        expect(ModelCompactionPolicy.parseCustomBudget('0.5M'), (
          tokens: 500000,
          percent: null,
        ));
        expect(ModelCompactionPolicy.parseCustomBudget('256,000'), (
          tokens: 256000,
          percent: null,
        ));
        expect(ModelCompactionPolicy.parseCustomBudget('35%'), (
          tokens: null,
          percent: 35,
        ));
        expect(ModelCompactionPolicy.parseCustomBudget('3%'), isNull);
        expect(ModelCompactionPolicy.parseCustomBudget('100%'), isNull);
        expect(ModelCompactionPolicy.parseCustomBudget('500'), isNull);
        expect(ModelCompactionPolicy.parseCustomBudget('invalid'), isNull);

        final settings = const AppSettings()
            .withModelCompactionPolicy(
              agentId: 'agy',
              modelId: 'gemini-neon',
              policy: const ModelCompactionPolicy(
                enabled: true,
                budgetPercent: 25,
              ),
            )
            .withModelCompactionPolicy(
              agentId: 'codex',
              modelId: 'gpt-5',
              policy: const ModelCompactionPolicy(
                enabled: true,
                budgetTokens: 150000,
              ),
            );

        final roundTripped = AppSettings.fromJson(settings.toJson());
        final agyNeon = roundTripped.compactionPolicyFor(
          agentId: 'agy',
          modelId: 'gemini-neon',
        );
        expect(agyNeon.enabled, isTrue);
        expect(agyNeon.budgetPercent, 25);
        expect(agyNeon.resolveEffectiveLimit(1000000), 250000);

        final agyOther = roundTripped.compactionPolicyFor(
          agentId: 'agy',
          modelId: 'gemini-flash',
        );
        expect(agyOther.enabled, isFalse);
        expect(agyOther.toCompactionPolicyJson()['forwardNativeEnv'], isFalse);

        final codex = roundTripped.compactionPolicyFor(
          agentId: 'codex',
          modelId: 'gpt-5',
        );
        expect(codex.enabled, isTrue);
        expect(codex.budgetTokens, 150000);

        expect(
          AgentProviderKind.antigravity.nativeAutoCompactEnvVar,
          'AGY_CLI_AUTO_COMPACT_OVERRIDE',
        );
        expect(
          AgentProviderKind.antigravity.supportsNativePercentCompact,
          isTrue,
        );
        expect(AgentProviderKind.codex.nativeAutoCompactEnvVar, isNull);
      },
    );
  });

  group('TelemetryStatusBar widget', () {
    SessionSnapshot buildSnapshot(
      SessionUsage usage, {
      SessionStatus status = SessionStatus.idle,
    }) => SessionSnapshot(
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

    testWidgets(
      'renders budget, cache, live TPS, compacting pill, and invokes compact',
      (tester) async {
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

        await tester.tap(
          find.byKey(const ValueKey<String>('status-bar-compact-button')),
        );
        expect(compactTapped, 1);

        await tester.tap(
          find.byKey(const ValueKey<String>('status-bar-context')),
        );
        expect(usageTapped, 1);
      },
    );

    testWidgets(
      'shows -- for unreported cache and disables compact while compacting',
      (tester) async {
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
            TelemetryStatusBar(session: snap, onCompact: () => compactTapped++),
          ),
        );

        expect(
          find.byKey(const ValueKey<String>('status-bar-compacting')),
          findsOneWidget,
        );
        expect(find.text('Cache --'), findsOneWidget);
        expect(find.text('-- tok/s'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('status-bar-compact-button')),
        );
        expect(compactTapped, 0);
      },
    );

    testWidgets('folds gracefully at narrow widths without overflow', (
      tester,
    ) async {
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

    testWidgets(
      'displays calm -- / budget when post-compaction usage is pending refresh',
      (tester) async {
        final snap = buildSnapshot(
          const SessionUsage(
            contextUsed: 0,
            contextSize: 1000000,
            effectiveCompactLimit: 200000,
            contextUsagePendingRefresh: true,
          ),
        );

        await tester.pumpWidget(wrap(TelemetryStatusBar(session: snap)));

        expect(find.text('-- / 200k'), findsOneWidget);
        expect(find.text('0 / 200k'), findsNothing);
      },
    );

    test('ModelCompactionPolicy.resolveEffectiveLimit adapts dynamically', () {
      expect(
        ModelCompactionPolicy.nativeDefault.resolveEffectiveLimit(1000000),
        isNull,
      );
      expect(
        const ModelCompactionPolicy(
          enabled: true,
          budgetPercent: 25,
        ).resolveEffectiveLimit(1000000),
        250000,
      );
      expect(
        const ModelCompactionPolicy(
          enabled: true,
          budgetTokens: 200000,
        ).resolveEffectiveLimit(1000000),
        200000,
      );
      expect(
        const ModelCompactionPolicy(
          enabled: true,
          budgetTokens: 200000,
        ).resolveEffectiveLimit(128000),
        128000,
      );
    });
  });
}
