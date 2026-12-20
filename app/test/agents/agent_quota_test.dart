import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_quota.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/session/polyglot_db.dart';

const String _sampleAgyUsageJson = '''
{
  "command": {
    "name": "usage",
    "data": {
      "description": "Account quota windows across model groups",
      "groups": [
        {
          "name": "Gemini Models",
          "description": "Models within this group: Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Hydrogen",
          "buckets": [
            {
              "id": "gemini-weekly",
              "name": "Weekly Limit",
              "window": "weekly",
              "remaining_fraction": 0.92,
              "reset_time": "2026-12-12T10:00:00Z"
            },
            {
              "id": "gemini-5h",
              "name": "5-Hour Limit",
              "window": "5h",
              "remaining_fraction": 1.0,
              "reset_time": "1970-01-01T00:00:00Z"
            }
          ]
        },
        {
          "name": "Claude and GPT models",
          "description": "Models within this group: Claude Opus 5.5, Claude Sonnet 5.5",
          "buckets": [
            {
              "id": "third-party-5h",
              "name": "5-Hour Limit",
              "window": "5h",
              "remaining_fraction": 0.34,
              "reset_time": "2026-12-06T06:45:00Z"
            },
            {
              "id": "third-party-weekly",
              "name": "Weekly Limit",
              "window": "weekly",
              "remaining_fraction": 0.78,
              "reset_time": "2026-12-11T00:00:00Z"
            }
          ]
        }
      ]
    }
  }
}
''';

const String _sampleCodexStatusMarkdown = '''
## Session Status
- **Account:** ChatGPT plus (dev@example.com)
- **Model:** 6.2-astra
- **codex Weekly limit:** 98% left (resets 13:06 on 12月11日)
- **codex 5h limit:** 100% left (resets 14:24)
- **codex Credits:** 0
''';

final class _CountingQuotaProcessRunner implements ProcessRunner {
  int agyUsageCalls = 0;

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => '/usr/bin/$command';

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async {
    if (arguments.length >= 2 &&
        arguments[0] == 'usage' &&
        arguments[1] == '--json') {
      agyUsageCalls++;
      return const CommandOutput(
        exitCode: 0,
        stdout: _sampleAgyUsageJson,
        stderr: '',
      );
    }
    return const CommandOutput(exitCode: 0, stdout: '1.5.25', stderr: '');
  }

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

void main() {
  group('AgentQuota parsers & formatting', () {
    test('parses live agy usage --json, sorts 5h before weekly, ignores 1970 epoch', () {
      final now = DateTime.utc(2026, 12, 6, 2, 0);
      final snap = AgentQuotaSnapshot.parseAgyUsageJson(
        _sampleAgyUsageJson,
        tierLabel: 'Google AI Ultra',
        now: now,
      );

      expect(snap, isNotNull);
      expect(snap!.agentId, 'agy');
      expect(snap.tierLabel, 'Google AI Ultra');
      expect(snap.groups, hasLength(2));

      final gemini = snap.groups[0];
      expect(gemini.name, 'Gemini Models');
      expect(
        gemini.modelsSummary,
        'Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Hydrogen',
      );
      // Sorted: 5h first, then weekly
      expect(gemini.buckets[0].window, '5h');
      expect(gemini.buckets[0].label, '5-hour limit');
      expect(gemini.buckets[0].remainingPercent, 100);
      // 1970-01-01 sentinel produces null reset string
      expect(gemini.buckets[0].formattedReset(now), isNull);

      expect(gemini.buckets[1].window, 'weekly');
      expect(gemini.buckets[1].remainingPercent, 92);
      expect(gemini.buckets[1].formattedReset(now), 'Resets in 6d 8h');

      final claudeGpt = snap.groups[1];
      expect(claudeGpt.buckets[0].window, '5h');
      expect(claudeGpt.buckets[0].remainingPercent, 34);
      expect(claudeGpt.buckets[0].formattedReset(now), 'Resets in 4h 45m');
    });

    test('parses Codex /status markdown with normalized tier, email, credits, and localized resets', () {
      final now = DateTime.utc(2026, 12, 6, 2, 0);
      final snap = AgentQuotaSnapshot.parseCodexStatusMarkdown(
        _sampleCodexStatusMarkdown,
        now: now,
      );

      expect(snap, isNotNull);
      expect(snap!.agentId, 'codex');
      expect(snap.tierLabel, 'ChatGPT Plus');
      expect(snap.accountEmail, 'dev@example.com');
      expect(snap.creditsLabel, '0');
      expect(snap.groups, hasLength(1));

      final buckets = snap.groups.first.buckets;
      expect(buckets, hasLength(2));
      expect(buckets[0].window, '5h');
      expect(buckets[0].label, '5-hour limit');
      expect(buckets[0].remainingPercent, 100);
      expect(buckets[0].formattedReset(now), 'Resets 14:24');

      expect(buckets[1].window, 'weekly');
      expect(buckets[1].label, 'Weekly limit');
      expect(buckets[1].remainingPercent, 98);
      expect(buckets[1].formattedReset(now), 'Resets 13:06 on 12月11日');
    });

    test(
      'parses Grok _x.ai/billing JSON with Proto3 omitted-zero (100% left) and non-zero creditUsagePercent',
      () {
        final now = DateTime.utc(2026, 12, 6, 4, 20);
        // Recorded live SuperGrok response at 0% used (creditUsagePercent omitted)
        final freshSnap = AgentQuotaSnapshot.parseGrokBillingJson(
          const {
            'config': {
              'currentPeriod': {
                'type': 'USAGE_PERIOD_TYPE_WEEKLY',
                'start': '2026-11-30T06:40:26.843390+00:00',
                'end': '2026-12-07T06:40:26.843390+00:00',
              },
              'onDemandCap': {'val': 0},
              'onDemandUsed': {'val': 0},
              'prepaidBalance': {'val': 0},
              'isUnifiedBillingUser': true,
            },
            'subscription_tier': 'SuperGrok',
          },
          accountEmail: 'dev@example.com',
          now: now,
        );

        expect(freshSnap, isNotNull);
        expect(freshSnap!.agentId, 'grok');
        expect(freshSnap.tierLabel, 'SuperGrok');
        expect(freshSnap.accountEmail, 'dev@example.com');
        expect(freshSnap.groups.single.buckets.single.window, 'weekly');
        expect(freshSnap.groups.single.buckets.single.remainingPercent, 100);
        expect(
          freshSnap.groups.single.buckets.single.formattedReset(now),
          'Resets in 1d 2h',
        );

        // Non-zero usage with productUsage breakdown
        final usedSnap = AgentQuotaSnapshot.parseGrokBillingJson(
          const {
            'config': {
              'creditUsagePercent': 51.0,
              'currentPeriod': {
                'type': 'USAGE_PERIOD_TYPE_WEEKLY',
                'end': '2026-12-07T06:40:26.843390+00:00',
              },
              'productUsage': [
                {'product': 'GrokBuild', 'usagePercent': 49.0},
                {'product': 'GrokChat', 'usagePercent': 2.0},
              ],
              'isUnifiedBillingUser': true,
            },
            'subscription_tier': 'SuperGrok',
          },
          now: now,
        );
        expect(usedSnap, isNotNull);
        expect(usedSnap!.groups.single.buckets.single.remainingPercent, 49);
        expect(
          usedSnap.groups.single.modelsSummary,
          'Used: GrokBuild 49% · GrokChat 2%',
        );
      },
    );

    test('JSON round-trip and SQLite agent_quota_cache persistence', () {
      final now = DateTime.utc(2026, 12, 6, 2, 0);
      final agySnap = AgentQuotaSnapshot.parseAgyUsageJson(
        _sampleAgyUsageJson,
        tierLabel: 'Google AI Ultra',
        now: now,
      )!;
      final codexSnap = AgentQuotaSnapshot.parseCodexStatusMarkdown(
        _sampleCodexStatusMarkdown,
        now: now,
      )!;

      final db = PolyglotDatabase.inMemory();
      addTearDown(db.close);

      db.saveQuotaSnapshot(agySnap);
      db.saveQuotaSnapshot(codexSnap);

      final loaded = db.loadAllQuotaSnapshots();
      expect(loaded.keys, containsAll(['agy', 'codex']));
      expect(loaded['agy']!.groups, hasLength(2));
      expect(loaded['agy']!.groups[1].buckets[0].remainingPercent, 34);
      expect(loaded['codex']!.tierLabel, 'ChatGPT Plus');
      expect(loaded['codex']!.accountEmail, 'dev@example.com');
      expect(loaded['codex']!.creditsLabel, '0');
      expect(loaded['codex']!.groups.first.buckets[1].remainingPercent, 98);
    });

    test('AgentRegistry respects 5-minute freshness cache unless forced', () async {
      final tempDir = await Directory.systemTemp.createTemp('polyglot_quota_');
      final db = PolyglotDatabase.inMemory();
      final settings = SettingsService(
        store: JsonStore(filePath: p.join(tempDir.path, 'settings.json')),
      );
      final runner = _CountingQuotaProcessRunner();
      final registry = AgentRegistry(
        processRunner: runner,
        settingsService: settings,
        database: db,
      );
      addTearDown(() async {
        registry.dispose();
        settings.dispose();
        db.close();
        await tempDir.delete(recursive: true);
      });

      final first = await registry.refreshQuota('agy');
      expect(first, isNotNull);
      expect(runner.agyUsageCalls, 1);

      // Second non-forced refresh within 5 minutes returns cached snapshot without running process
      final cached = await registry.refreshQuota('agy');
      expect(cached, isNotNull);
      expect(runner.agyUsageCalls, 1);

      // Forced refresh queries live again
      final forced = await registry.refreshQuota('agy', force: true);
      expect(forced, isNotNull);
      expect(runner.agyUsageCalls, 2);

      // Persisted into SQLite for instant cold restore
      final persisted = db.loadAllQuotaSnapshots();
      expect(persisted['agy'], isNotNull);
    });

    test(
      'live E2E quota fetch against local Antigravity and Codex providers',
      () async {
        const runner = IoProcessRunner();
        final defaults = AgentPresets.defaults();
        final agyAdapter = AgentAdapterFactory.forProfile(
          defaults.firstWhere((p) => p.id == 'agy'),
        );
        final codexAdapter = AgentAdapterFactory.forProfile(
          defaults.firstWhere((p) => p.id == 'codex'),
        );

        final agySnap = await agyAdapter.fetchUsageQuota(runner);
        expect(agySnap, isNotNull);
        expect(agySnap!.hasBuckets, isTrue);

        final codexSnap = await codexAdapter.fetchUsageQuota(runner);
        expect(codexSnap, isNotNull);
        expect(codexSnap!.hasBuckets, isTrue);

        final grokAdapter = AgentAdapterFactory.forProfile(
          defaults.firstWhere((p) => p.id == 'grok'),
        );
        final grokSnap = await grokAdapter.fetchUsageQuota(runner);
        expect(grokSnap, isNotNull);
        expect(grokSnap!.hasBuckets, isTrue);

        // Print concise telemetry for verification logs.
        final now = DateTime.now();
        for (final snap in [agySnap, codexSnap, grokSnap]) {
          stdout.writeln(
            'LIVE_QUOTA[${snap.agentId}] tier=${snap.tierLabel} groups=${snap.groups.length}',
          );
          for (final g in snap.groups) {
            for (final b in g.buckets) {
              stdout.writeln(
                '  ${g.name} / ${b.label}: ${b.remainingPercent}% left (${b.formattedReset(now) ?? "full"})',
              );
            }
          }
        }
      },
      skip: Platform.environment['POLYGLOT_LIVE_QUOTA_TEST'] != '1',
      timeout: const Timeout(Duration(seconds: 90)),
    );
  });
}
