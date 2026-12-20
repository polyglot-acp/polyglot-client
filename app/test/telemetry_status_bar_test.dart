import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/settings/settings_primitives.dart';
import 'package:polyglot/ui/features/usage/usage_widgets.dart';
import 'package:polyglot/ui/shell/telemetry_status_bar.dart';

void main() {
  group('SessionUsage & CompactionEntry wire contract', () {
    test('roundtrips extended telemetry, compaction, and unified display helpers', () {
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
      expect(decoded.hasContextWindow, isTrue);
      expect(decoded.effectiveFraction, closeTo(105800 / 200000, 1e-6));
      expect(decoded.effectivePercent, 53);
      expect(decoded.formattedPercentLabel, '53%');
      expect(decoded.compactionInProgress, isTrue);
      expect(decoded.displayTps, 72.5);
      expect(decoded.isLiveTpsEstimate, isTrue);
      expect(decoded.displayCacheHitRatio, 0.84);
      expect(decoded.lastTurnTtftMs, 420);
      expect(decoded.lastTurnGenerationMs, 1800);
      expect(decoded.sessionCacheHitRatio, 0.9);

      const pending = SessionUsage(
        contextUsed: 0,
        contextSize: 1048576,
        effectiveCompactLimit: 200000,
        contextUsagePendingRefresh: true,
      );
      expect(pending.hasContextWindow, isTrue);
      expect(pending.effectiveFraction, 0.0);
      expect(pending.effectivePercent, 0);
      expect(pending.formattedPercentLabel, '--');
    });

    test('HubSessionMapper roundtrips CompactionEntry and persists usage_update', () {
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

      final initial = SessionSnapshot(
        id: 'sess-usage',
        agentProfileId: 'agy',
        workspacePath: '/tmp/acme/demo-app',
      );
      final applied = HubSessionMapper.applyDeltaOps(initial, <Object?>[
        <String, Object?>{
          'op': 'usage_update',
          'usage': <String, Object?>{
            'contextUsed': 42000,
            'contextSize': 1000000,
            'effectiveCompactLimit': 200000,
          },
        },
      ]);
      expect(applied.shouldSchedulePersist, isTrue);
      expect(applied.state.usage.contextUsed, 42000);
      expect(applied.state.usage.effectiveCompactLimit, 200000);
    });

    test('PolyglotDatabase indexes CompactionEntry summaries for transcript search', () {
      final db = PolyglotDatabase.inMemory();
      addTearDown(db.close);

      final snap = SessionSnapshot(
        id: 'sess-db-compact',
        title: 'Compaction Search Check',
        agentProfileId: 'agy',
        workspacePath: '/workspace/demo-app',
        usage: const SessionUsage(
          contextUsed: 12000,
          contextSize: 1000000,
          effectiveCompactLimit: 200000,
          contextUsagePendingRefresh: true,
          compactionInProgress: true,
        ),
        entries: <TranscriptEntry>[
          CompactionEntry(
            id: 'compact_search_1',
            timestamp: DateTime.utc(2026, 12, 20, 6, 0),
            status: CompactionStatus.completed,
            trigger: CompactionTrigger.manual,
            summary: 'Preserved quantum_flux_gate invariant.',
          ),
        ],
      );
      db.saveSession(snap);

      final hits = db.searchTranscripts('quantum_flux_gate');
      expect(hits, hasLength(1));
      expect(hits.single.sessionId, 'sess-db-compact');
      expect(hits.single.entryKind, 'compaction');

      final restored = db.loadAllSessions().single;
      expect(restored.usage.compactionInProgress, isFalse);
      expect(restored.usage.contextUsagePendingRefresh, isFalse);
    });

    test(
      'per-model compaction policy enforces strict agent::model key isolation and non-destructive toggle',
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

        expect(AppSettings.parseCompactionModelKey('agy::gemini-neon'), (
          agentId: 'agy',
          modelId: 'gemini-neon',
        ));
        expect(AppSettings.parseCompactionModelKey('agy'), (
          agentId: 'agy',
          modelId: null,
        ));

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
        expect(agyNeon.hasConfiguredBudget, isTrue);

        // Unconfigured model on same agent stays isolated at native default.
        final agyOther = roundTripped.compactionPolicyFor(
          agentId: 'agy',
          modelId: 'gemini-flash',
        );
        expect(agyOther.enabled, isFalse);
        expect(agyOther.toCompactionPolicyJson()['forwardNativeEnv'], isFalse);

        // Missing modelId returns native default rather than leaking across models.
        final agyUnknownModel = roundTripped.compactionPolicyFor(
          agentId: 'agy',
          modelId: null,
        );
        expect(agyUnknownModel.enabled, isFalse);

        // Non-destructive toggle off preserves saved custom budget in storage.
        final toggledOff = roundTripped.withModelCompactionPolicy(
          agentId: 'agy',
          modelId: 'gemini-neon',
          policy: agyNeon.copyWith(enabled: false),
        );
        final savedOff = toggledOff.compactionPolicyFor(
          agentId: 'agy',
          modelId: 'gemini-neon',
        );
        expect(savedOff.enabled, isFalse);
        expect(savedOff.budgetPercent, 25);
        final wireOff = savedOff.toCompactionPolicyJson();
        expect(wireOff['postTurnAutoCompact'], isFalse);
        expect(wireOff['forwardNativeEnv'], isFalse);
        expect(wireOff.containsKey('budgetPercent'), isFalse);
        expect(wireOff.containsKey('budgetTokens'), isFalse);

        // Explicit removal deletes the stored entry.
        final removed = toggledOff.withoutModelCompactionPolicy(
          AppSettings.compactionModelKey('agy', 'gemini-neon'),
        );
        expect(
          removed.modelCompactionPolicies.containsKey('agy::gemini-neon'),
          isFalse,
        );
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
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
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
      'renders workspace, branch, budget, cache, live TPS, and confirms compact via popover',
      (tester) async {
        var compactTapped = 0;
        String? capturedInstructions;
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
              gitBranch: 'feat/demo',
              onCompact: ({instructions}) {
                compactTapped++;
                capturedInstructions = instructions;
              },
              onOpenUsage: () => usageTapped++,
            ),
          ),
        );

        expect(find.text('demo-app · feat/demo'), findsOneWidget);
        expect(find.text('106k / 200k'), findsOneWidget);
        expect(find.text('Cache 84%'), findsOneWidget);
        expect(find.text('~72.5 tok/s'), findsOneWidget);
        expect(find.text('Compact'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('status-bar-compact-button')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('compact-confirm-popover')),
          findsOneWidget,
        );
        expect(compactTapped, 0);

        await tester.enterText(
          find.byKey(const ValueKey<String>('compact-popover-instructions')),
          'Keep ADR decisions',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('compact-popover-confirm')),
        );
        await tester.pumpAndSettle();

        expect(compactTapped, 1);
        expect(capturedInstructions, 'Keep ADR decisions');

        await tester.tap(
          find.byKey(const ValueKey<String>('status-bar-context')),
        );
        expect(usageTapped, 1);
      },
    );

    testWidgets(
      'renders calm 26px skeleton dock when no session is active',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            const TelemetryStatusBar(
              session: null,
              fallbackWorkspacePath: '/workspace/demo-app',
            ),
          ),
        );

        final bar = tester.getSize(
          find.byKey(const ValueKey<String>('telemetry-status-bar')),
        );
        expect(bar.height, TelemetryStatusBar.barHeight);
        expect(find.text('demo-app'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('status-bar-compact-button')),
          findsNothing,
        );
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
            TelemetryStatusBar(
              session: snap,
              onCompact: ({instructions}) => compactTapped++,
            ),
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
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.byKey(const ValueKey<String>('compact-confirm-popover')),
          findsNothing,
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
        wrap(
          TelemetryStatusBar(
            session: snap,
            onCompact: ({instructions}) {},
          ),
          width: 380,
        ),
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
  });

  group('AutoCompactionSettingsSection widget', () {
    testWidgets('toggles custom budget non-destructively and removes policy', (
      tester,
    ) async {
      final tempDir = Directory.systemTemp.createTempSync(
        'polyglot_compaction_settings_test_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final settingsService = SettingsService(
        store: JsonStore(
          filePath: '${tempDir.path}${Platform.pathSeparator}settings.json',
        ),
      );
      addTearDown(settingsService.dispose);
      await settingsService.update(
        (cur) => cur.withModelCompactionPolicy(
          agentId: 'agy',
          modelId: 'gemini-neon',
          policy: const ModelCompactionPolicy(enabled: true, budgetPercent: 25),
        ),
      );
      final registry = AgentRegistry(
        processRunner: IoProcessRunner(),
        settingsService: settingsService,
      );
      addTearDown(registry.dispose);
      var notifyCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: AutoCompactionSettingsSection(
                settingsService: settingsService,
                agentRegistry: registry,
                nativeAutoCompactEnvVarFor: (id) =>
                    id == 'agy' ? 'EXAMPLE_AUTO_COMPACT_ENV' : null,
                onPoliciesChanged: () => notifyCount++,
              ),
            ),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey<String>('settings-auto-compaction-section')),
        findsOneWidget,
      );
      expect(find.text('Native support'), findsOneWidget);
      expect(find.text('Custom budget'), findsOneWidget);

      // Toggle off to Provider native without destroying saved 25% threshold.
      await tester.tap(find.byType(SettingsToggleSwitch));
      await tester.pumpAndSettle();

      final disabledPolicy = settingsService.settings.compactionPolicyFor(
        agentId: 'agy',
        modelId: 'gemini-neon',
      );
      expect(disabledPolicy.enabled, isFalse);
      expect(disabledPolicy.budgetPercent, 25);
      expect(find.text('Provider native'), findsOneWidget);
      expect(notifyCount, 1);

      // Toggle back on restores the saved 25% threshold.
      await tester.tap(find.byType(SettingsToggleSwitch));
      await tester.pumpAndSettle();
      final reenabledPolicy = settingsService.settings.compactionPolicyFor(
        agentId: 'agy',
        modelId: 'gemini-neon',
      );
      expect(reenabledPolicy.enabled, isTrue);
      expect(reenabledPolicy.budgetPercent, 25);
      expect(find.text('Custom budget'), findsOneWidget);
      expect(notifyCount, 2);

      // Tap Remove to delete the stored per-model override.
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      expect(
        settingsService.settings.modelCompactionPolicies.containsKey(
          'agy::gemini-neon',
        ),
        isFalse,
      );
      expect(notifyCount, 3);
    });
  });
}
