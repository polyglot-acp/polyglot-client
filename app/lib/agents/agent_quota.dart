import 'dart:convert';

/// A single rate-limit / quota window bucket (e.g., 5-hour or weekly limit).
final class AgentQuotaBucket {
  const AgentQuotaBucket({
    required this.id,
    required this.label,
    required this.window,
    required this.remainingFraction,
    this.resetAt,
    this.resetLabel,
    this.description,
  });

  factory AgentQuotaBucket.fromJson(Map<String, Object?> json) {
    final rem = json['remainingFraction'];
    final resetMs = json['resetAtMs'];
    return AgentQuotaBucket(
      id: (json['id'] as String?) ?? '',
      label: (json['label'] as String?) ?? 'Limit',
      window: (json['window'] as String?) ?? 'custom',
      remainingFraction: rem is num ? rem.toDouble().clamp(0.0, 1.0) : 1.0,
      resetAt: resetMs is int
          ? DateTime.fromMillisecondsSinceEpoch(resetMs, isUtc: true)
          : null,
      resetLabel: json['resetLabel'] as String?,
      description: json['description'] as String?,
    );
  }

  final String id;
  final String label;

  /// Canonical window tag (`"5h"`, `"weekly"`, or `"custom"`).
  final String window;

  /// Fraction of quota remaining in `[0.0, 1.0]`.
  final double remainingFraction;

  /// Exact UTC reset timestamp when provided by the provider.
  final DateTime? resetAt;

  /// Raw provider-formatted reset string fallback (e.g. Codex `"resets 14:24"`).
  final String? resetLabel;

  /// Optional explanatory note from the provider.
  final String? description;

  /// Whole percentage remaining (`0`–`100`).
  int get remainingPercent => (remainingFraction * 100).round().clamp(0, 100);

  /// Human-readable reset timing relative to [now] (or raw [resetLabel]).
  String? formattedReset(DateTime now) {
    final ts = resetAt;
    // Ignore Unix epoch sentinel (1970-01-01) returned when window is unused/full.
    if (ts != null && ts.year > 1971) {
      final diff = ts.toUtc().difference(now.toUtc());
      if (diff.isNegative || diff.inMinutes < 1) {
        return 'Resets soon';
      }
      if (diff.inDays >= 1) {
        final days = diff.inDays;
        final hours = diff.inHours % 24;
        return hours > 0 ? 'Resets in ${days}d ${hours}h' : 'Resets in ${days}d';
      }
      if (diff.inHours >= 1) {
        final hours = diff.inHours;
        final mins = diff.inMinutes % 60;
        return mins > 0
            ? 'Resets in ${hours}h ${mins}m'
            : 'Resets in ${hours}h';
      }
      return 'Resets in ${diff.inMinutes}m';
    }
    final raw = resetLabel?.trim();
    if (raw != null && raw.isNotEmpty) {
      final capitalized =
          raw[0].toUpperCase() + (raw.length > 1 ? raw.substring(1) : '');
      return capitalized;
    }
    return null;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'label': label,
    'window': window,
    'remainingFraction': remainingFraction,
    if (resetAt != null) 'resetAtMs': resetAt!.toUtc().millisecondsSinceEpoch,
    'resetLabel': ?resetLabel,
    'description': ?description,
  };
}

/// Logical model group sharing one or more quota buckets (e.g., Antigravity's
/// `"Gemini Models"` vs `"Claude and GPT models"`, or Codex's `"Codex"`).
final class AgentQuotaGroup {
  const AgentQuotaGroup({
    required this.name,
    required this.buckets,
    this.modelsSummary,
  });

  factory AgentQuotaGroup.fromJson(Map<String, Object?> json) {
    final rawBuckets = json['buckets'];
    final buckets = rawBuckets is List<Object?>
        ? rawBuckets
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => AgentQuotaBucket.fromJson(m.cast<String, Object?>()),
              )
              .toList(growable: false)
        : const <AgentQuotaBucket>[];
    return AgentQuotaGroup(
      name: (json['name'] as String?) ?? 'Models',
      modelsSummary: json['modelsSummary'] as String?,
      buckets: List<AgentQuotaBucket>.unmodifiable(buckets),
    );
  }

  final String name;
  final String? modelsSummary;
  final List<AgentQuotaBucket> buckets;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'modelsSummary': ?modelsSummary,
    'buckets': buckets.map((b) => b.toJson()).toList(growable: false),
  };
}

/// Complete cached subscription quota snapshot for one ACP provider.
final class AgentQuotaSnapshot {
  const AgentQuotaSnapshot({
    required this.agentId,
    required this.fetchedAt,
    required this.groups,
    this.tierLabel,
    this.accountEmail,
    this.creditsLabel,
    this.description,
    this.source,
  });

  factory AgentQuotaSnapshot.fromJson(Map<String, Object?> json) {
    final rawGroups = json['groups'];
    final groups = rawGroups is List<Object?>
        ? rawGroups
              .whereType<Map<Object?, Object?>>()
              .map(
                (m) => AgentQuotaGroup.fromJson(m.cast<String, Object?>()),
              )
              .toList(growable: false)
        : const <AgentQuotaGroup>[];
    final fetchedMs = json['fetchedAtMs'];
    return AgentQuotaSnapshot(
      agentId: (json['agentId'] as String?) ?? '',
      tierLabel: json['tierLabel'] as String?,
      accountEmail: json['accountEmail'] as String?,
      creditsLabel: json['creditsLabel'] as String?,
      description: json['description'] as String?,
      source: json['source'] as String?,
      fetchedAt: fetchedMs is int
          ? DateTime.fromMillisecondsSinceEpoch(fetchedMs)
          : DateTime.now(),
      groups: List<AgentQuotaGroup>.unmodifiable(groups),
    );
  }

  final String agentId;
  final String? tierLabel;
  final String? accountEmail;
  final String? creditsLabel;
  final String? description;
  final String? source;
  final DateTime fetchedAt;
  final List<AgentQuotaGroup> groups;

  bool get hasBuckets => groups.any((g) => g.buckets.isNotEmpty);

  Map<String, Object?> toJson() => <String, Object?>{
    'agentId': agentId,
    'tierLabel': ?tierLabel,
    'accountEmail': ?accountEmail,
    'creditsLabel': ?creditsLabel,
    'description': ?description,
    'source': ?source,
    'fetchedAtMs': fetchedAt.millisecondsSinceEpoch,
    'groups': groups.map((g) => g.toJson()).toList(growable: false),
  };

  /// Parses live `agy usage --json` stdout into a structured [AgentQuotaSnapshot].
  static AgentQuotaSnapshot? parseAgyUsageJson(
    String rawStdout, {
    String agentId = 'agy',
    String? tierLabel,
    DateTime? now,
  }) {
    final trimmed = rawStdout.trim();
    if (trimmed.isEmpty) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map<Object?, Object?>) return null;
      final cmd = decoded['command'];
      final data = cmd is Map<Object?, Object?> ? cmd['data'] : decoded['data'];
      if (data is! Map<Object?, Object?>) return null;

      final rawGroups = data['groups'];
      if (rawGroups is! List<Object?>) return null;

      final groups = <AgentQuotaGroup>[];
      for (final rawGroup in rawGroups) {
        if (rawGroup is! Map<Object?, Object?>) continue;
        final gName = (rawGroup['name'] as String?)?.trim() ?? 'Models';
        final rawDesc = (rawGroup['description'] as String?)?.trim();
        final modelsSummary = rawDesc?.replaceFirst(
          RegExp(r'^Models within this group:\s*', caseSensitive: false),
          '',
        );

        final rawBuckets = rawGroup['buckets'];
        if (rawBuckets is! List<Object?>) continue;

        final buckets = <AgentQuotaBucket>[];
        for (final rawBucket in rawBuckets) {
          if (rawBucket is! Map<Object?, Object?>) continue;
          final id = (rawBucket['id'] as String?) ?? '$gName-${buckets.length}';
          final window = (rawBucket['window'] as String?)?.toLowerCase().trim() ?? 'custom';
          final label = switch (window) {
            '5h' => '5-hour limit',
            'weekly' => 'Weekly limit',
            _ => (rawBucket['name'] as String?) ?? 'Limit',
          };
          final remRaw = rawBucket['remaining_fraction'];
          final remaining = remRaw is num ? remRaw.toDouble().clamp(0.0, 1.0) : 1.0;
          final resetRaw = rawBucket['reset_time'] as String?;
          final resetAt = resetRaw != null ? DateTime.tryParse(resetRaw) : null;
          buckets.add(
            AgentQuotaBucket(
              id: id,
              label: label,
              window: window,
              remainingFraction: remaining,
              resetAt: resetAt,
              description: rawBucket['description'] as String?,
            ),
          );
        }

        // Order consistently: 5-hour window first, then weekly window.
        buckets.sort((a, b) {
          int rank(String w) => switch (w) {
            '5h' => 0,
            'weekly' => 1,
            _ => 2,
          };
          return rank(a.window).compareTo(rank(b.window));
        });

        if (buckets.isNotEmpty) {
          groups.add(
            AgentQuotaGroup(
              name: gName,
              modelsSummary: modelsSummary,
              buckets: List<AgentQuotaBucket>.unmodifiable(buckets),
            ),
          );
        }
      }

      if (groups.isEmpty) return null;
      return AgentQuotaSnapshot(
        agentId: agentId,
        tierLabel: tierLabel,
        description: data['description'] as String?,
        source: 'agy_usage_json',
        fetchedAt: now ?? DateTime.now(),
        groups: List<AgentQuotaGroup>.unmodifiable(groups),
      );
    } catch (_) {
      return null;
    }
  }

  /// Parses live Codex ACP `/status` Markdown output into a structured
  /// [AgentQuotaSnapshot] (zero LLM tokens consumed).
  static AgentQuotaSnapshot? parseCodexStatusMarkdown(
    String markdown, {
    String agentId = 'codex',
    String? fallbackTierLabel,
    DateTime? now,
  }) {
    if (markdown.trim().isEmpty) return null;

    String? tierLabel = fallbackTierLabel;
    String? email;
    String? credits;
    final buckets = <AgentQuotaBucket>[];

    // Account line: `**Account:** ChatGPT plus (user@example.com)`
    final accountMatch = RegExp(
      r'\*\*Account:\*\*\s*([^\r\n]+)',
      caseSensitive: false,
    ).firstMatch(markdown);
    if (accountMatch != null) {
      final raw = accountMatch.group(1)!.trim();
      final emailMatch = RegExp(r'\(([^)@\s]+@[^)\s]+)\)').firstMatch(raw);
      if (emailMatch != null) {
        email = emailMatch.group(1)!.trim();
      }
      final planText = raw.replaceAll(RegExp(r'\([^)]*\)'), '').trim();
      if (planText.isNotEmpty) {
        // Normalize "ChatGPT plus" -> "ChatGPT Plus"
        tierLabel = planText.replaceFirstMapped(
          RegExp(r'^(ChatGPT)\s+([a-z])', caseSensitive: false),
          (m) => '${m.group(1)} ${m.group(2)!.toUpperCase()}',
        );
      }
    }

    // Quota lines:
    // `**codex 5h limit:** 100% left (resets 14:24)`
    // `**codex Weekly limit:** 98% left (resets 13:06 on 12月11日)`
    final limitMatches = RegExp(
      r'\*\*[^*\r\n]*?(5h|weekly|\d+\s*h(?:our)?s?)\s+limit:\*\*\s*(\d+(?:\.\d+)?)%\s*(?:left|remaining)(?:\s*\(([^)\r\n]+)\))?',
      caseSensitive: false,
    ).allMatches(markdown);

    for (final m in limitMatches) {
      final rawWin = m.group(1)!.toLowerCase().replaceAll(RegExp(r'\s+'), '');
      final pct = double.tryParse(m.group(2)!) ?? 100.0;
      final resetText = m.group(3)?.trim();
      final isWeekly = rawWin == 'weekly';
      final window = isWeekly ? 'weekly' : (rawWin.startsWith('5h') ? '5h' : rawWin);
      final label = isWeekly
          ? 'Weekly limit'
          : (window == '5h' ? '5-hour limit' : '$rawWin limit');
      buckets.add(
        AgentQuotaBucket(
          id: 'codex-$window',
          label: label,
          window: window,
          remainingFraction: (pct / 100.0).clamp(0.0, 1.0),
          resetLabel: resetText,
        ),
      );
    }

    final creditsMatch = RegExp(
      r'\*\*[^*\r\n]*Credits:\*\*\s*([^\r\n]+)',
      caseSensitive: false,
    ).firstMatch(markdown);
    if (creditsMatch != null) {
      final rawCred = creditsMatch.group(1)!.trim();
      if (rawCred.isNotEmpty) {
        credits = rawCred;
      }
    }

    if (buckets.isEmpty) return null;

    buckets.sort((a, b) {
      int rank(String w) => switch (w) {
        '5h' => 0,
        'weekly' => 1,
        _ => 2,
      };
      return rank(a.window).compareTo(rank(b.window));
    });

    return AgentQuotaSnapshot(
      agentId: agentId,
      tierLabel: tierLabel,
      accountEmail: email,
      creditsLabel: credits,
      source: 'codex_status',
      fetchedAt: now ?? DateTime.now(),
      groups: [
        AgentQuotaGroup(
          name: 'Codex Models',
          modelsSummary: 'All Codex models share 5-hour and weekly windows',
          buckets: List<AgentQuotaBucket>.unmodifiable(buckets),
        ),
      ],
    );
  }

  /// Parses live Grok Build `_x.ai/billing` JSON response into a structured
  /// [AgentQuotaSnapshot] (zero LLM tokens consumed).
  ///
  /// Handles Proto3 JSON omission of default zero values (`creditUsagePercent`
  /// omitted at 0% usage → `100% left`) as well as non-zero usage percentages,
  /// `productUsage` breakdowns, and weekly/daily/monthly period reset timestamps.
  static AgentQuotaSnapshot? parseGrokBillingJson(
    Map<String, Object?> billingJson, {
    String agentId = 'grok',
    String? accountEmail,
    String? fallbackTierLabel,
    DateTime? now,
  }) {
    final rawConfig = billingJson['config'];
    final config = rawConfig is Map<Object?, Object?>
        ? rawConfig
        : billingJson;

    final rawTier = billingJson['subscription_tier'] ??
        billingJson['subscriptionTier'] ??
        config['subscription_tier'] ??
        config['subscriptionTier'];
    final tierLabel = (rawTier is String && rawTier.trim().isNotEmpty)
        ? rawTier.trim()
        : fallbackTierLabel;

    final rawPeriod = config['currentPeriod'] ?? config['current_period'];
    final period = rawPeriod is Map<Object?, Object?> ? rawPeriod : null;
    final isUnified = config['isUnifiedBillingUser'] == true ||
        config['is_unified_billing_user'] == true;

    const percentKeys = [
      'creditUsagePercent',
      'credit_usage_percent',
      'usagePercent',
      'usage_percent',
      'usedPercent',
      'used_percent',
    ];
    double? usedPercent = _readPercent(config, percentKeys) ??
        (period != null ? _readPercent(period, percentKeys) : null);

    // Optional per-product usage breakdown (`GrokBuild`, `GrokChat`, etc.)
    final productSummaryParts = <String>[];
    double productPercentSum = 0;
    var hasProductPercent = false;
    final rawProducts = config['productUsage'] ?? config['product_usage'];
    if (rawProducts is List<Object?>) {
      for (final item in rawProducts) {
        if (item is! Map<Object?, Object?>) continue;
        final name = (item['product'] ?? item['name'])?.toString().trim();
        final pct = _readPercent(item, const [
          'usagePercent',
          'usage_percent',
          'percent',
        ]);
        if (pct != null) {
          productPercentSum += pct;
          hasProductPercent = true;
          if (name != null && name.isNotEmpty) {
            productSummaryParts.add('$name ${pct.round()}%');
          }
        }
      }
    }

    if (usedPercent == null) {
      if (hasProductPercent) {
        usedPercent = productPercentSum;
      } else if (period != null || isUnified) {
        // Proto3 JSON drops default zero values: omitted creditUsagePercent
        // alongside an active currentPeriod means 0% used (100% remaining).
        usedPercent = 0.0;
      } else {
        return null;
      }
    }

    final rawType = (period?['type']?.toString() ?? '').toUpperCase();
    final (window, label) = switch (rawType) {
      final t when t.contains('5_HOUR') || t.contains('5H') => (
        '5h',
        '5-hour limit',
      ),
      final t when t.contains('DAILY') || t.contains('DAY') => (
        'daily',
        'Daily limit',
      ),
      final t when t.contains('MONTHLY') || t.contains('MONTH') => (
        'monthly',
        'Monthly limit',
      ),
      final t when t.contains('WEEKLY') || t.contains('WEEK') => (
        'weekly',
        'Weekly limit',
      ),
      _ => ('weekly', 'Weekly limit'),
    };

    final rawEnd =
        period?['end'] ??
        config['billingPeriodEnd'] ??
        config['billing_period_end'];
    final resetAt = rawEnd is String ? DateTime.tryParse(rawEnd.trim()) : null;
    final remainingFraction = ((100.0 - usedPercent) / 100.0).clamp(0.0, 1.0);

    final buckets = <AgentQuotaBucket>[
      AgentQuotaBucket(
        id: 'grok-$window',
        label: label,
        window: window,
        remainingFraction: remainingFraction,
        resetAt: resetAt,
      ),
    ];

    final modelsSummary = productSummaryParts.isNotEmpty
        ? 'Used: ${productSummaryParts.join(' · ')}'
        : 'Shared across Grok Build & Grok models';

    return AgentQuotaSnapshot(
      agentId: agentId,
      tierLabel: tierLabel,
      accountEmail: accountEmail,
      source: 'grok_billing',
      fetchedAt: now ?? DateTime.now(),
      groups: [
        AgentQuotaGroup(
          name: 'Grok Models',
          modelsSummary: modelsSummary,
          buckets: List<AgentQuotaBucket>.unmodifiable(buckets),
        ),
      ],
    );
  }

  static double? _readPercent(Map<Object?, Object?> map, List<String> keys) {
    for (final key in keys) {
      final raw = map[key];
      if (raw is num) return raw.toDouble();
      if (raw is String) {
        final parsed = double.tryParse(raw.trim());
        if (parsed != null) return parsed;
      }
    }
    return null;
  }
}
