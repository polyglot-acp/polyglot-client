import 'dart:async';

import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_adapter.dart';
import '../../../agents/agent_profile.dart';
import '../../../agents/agent_quota.dart';
import '../../../agents/agent_registry.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../session/transcript_models.dart';
import '../../design/aerospace_icons.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/provider_icon.dart';
import '../settings/settings_primitives.dart';
import '../transcript/turn_stats_footer.dart';

/// Compact human-readable token formatter (`840`, `14.2k`, `200k`, `1.2M`).
String formatCompactTokens(int count) {
  if (count >= 1000000) {
    final m = count / 1000000;
    return '${m.toStringAsFixed(count % 1000000 == 0 ? 0 : 1)}M';
  }
  if (count >= 1000) {
    final k = count / 1000;
    return '${k.toStringAsFixed(count >= 100000 || count % 1000 == 0 ? 0 : 1)}k';
  }
  return '$count';
}

/// Relative timestamp formatter for quota snapshot freshness.
String formatQuotaUpdatedAt(DateTime fetchedAt, DateTime now) {
  final diff = now.difference(fetchedAt);
  if (diff.isNegative || diff.inMinutes < 1) return 'Updated just now';
  if (diff.inHours < 1) return 'Updated ${diff.inMinutes}m ago';
  if (diff.inDays < 1) return 'Updated ${diff.inHours}h ago';
  return 'Updated ${diff.inDays}d ago';
}

/// Semantic quota health color based on fraction remaining (`0.0..1.0`).
Color quotaRemainingColor(PolyglotColors colors, double remainingFraction) {
  if (remainingFraction <= 0.15) return colors.statusDanger;
  if (remainingFraction <= 0.35) return colors.accentSecondary;
  return colors.statusOk;
}

/// Single subscription rate-limit bar (`5-hour limit`, `Weekly limit`, etc.).
final class QuotaBucketRow extends StatelessWidget {
  const QuotaBucketRow({super.key, required this.bucket, this.now});

  final AgentQuotaBucket bucket;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final clamped = bucket.remainingFraction.clamp(0.0, 1.0);
    final barColor = quotaRemainingColor(colors, clamped);
    final resetText = bucket.formattedReset(now ?? DateTime.now());

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                bucket.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12,
                  weight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              context.l10n.usagePercentLeft(bucket.remainingPercent),
              style: PolyglotTypography.mono(
                barColor,
                size: 11.5,
                weight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: SizedBox(
            height: 5,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(
                  color: isDark
                      ? colors.bgCanvas.withValues(alpha: 0.72)
                      : colors.borderSubtle.withValues(alpha: 0.65),
                ),
                TweenAnimationBuilder<double>(
                  tween: Tween<double>(end: clamped),
                  duration: PolyglotMotion.normal(context),
                  curve: PolyglotMotion.easeOut,
                  builder: (context, value, _) => FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: value.clamp(0.0, 1.0),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: barColor,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (resetText != null) ...[
          const SizedBox(height: 4),
          Text(
            resetText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 11,
              weight: FontWeight.w400,
            ),
          ),
        ],
      ],
    );
  }
}

/// Calm tonal card rendering subscription quota windows (5h / weekly) for one
/// ACP provider — shared between `Settings → Usage` and the right `ContextPanel`.
final class ProviderQuotaCard extends StatelessWidget {
  const ProviderQuotaCard({
    super.key,
    required this.adapter,
    required this.snapshot,
    required this.isLoading,
    this.tierLabel,
    this.errorMessage,
    this.onRefresh,
    this.compact = false,
    this.now,
  });

  final AgentAdapter adapter;
  final AgentQuotaSnapshot? snapshot;
  final bool isLoading;
  final String? tierLabel;
  final String? errorMessage;
  final VoidCallback? onRefresh;
  final bool compact;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final effectiveNow = now ?? DateTime.now();
    final effectiveTier = snapshot?.tierLabel ?? tierLabel;
    final metaParts = <String>[
      if (snapshot != null)
        formatQuotaUpdatedAt(snapshot!.fetchedAt, effectiveNow),
      if (!compact &&
          snapshot?.accountEmail != null &&
          snapshot!.accountEmail!.isNotEmpty)
        snapshot!.accountEmail!,
      if (snapshot?.creditsLabel != null && snapshot!.creditsLabel!.isNotEmpty)
        'Credits: ${snapshot!.creditsLabel}',
    ];

    return Container(
      padding: EdgeInsets.all(compact ? 13 : 15),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Provider header
          Row(
            children: [
              Container(
                width: compact ? 28 : 32,
                height: compact ? 28 : 32,
                decoration: BoxDecoration(
                  color: colors.bgCanvas.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Center(
                  child: ProviderIcon(
                    kind: adapter.providerKind,
                    size: compact ? 15 : 17,
                    branded: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            adapter.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 13,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (effectiveTier != null &&
                            effectiveTier.isNotEmpty) ...[
                          const SizedBox(width: 7),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colors.bgSubtle,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              effectiveTier,
                              style: PolyglotTypography.uiLabel(
                                colors.textSecondary,
                                size: 10.5,
                                weight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (metaParts.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        metaParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 11,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (adapter.supportsSubscriptionQuota && onRefresh != null) ...[
                const SizedBox(width: 8),
                _QuotaRefreshChip(
                  isLoading: isLoading,
                  compact: compact,
                  onTap: isLoading ? null : onRefresh,
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          // Card body
          if (!adapter.supportsSubscriptionQuota)
            Text(
              'Rolling 5-hour and weekly account limits are not exposed by this ACP server. Session context and token counts remain tracked in the Context Panel.',
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 11.5,
                weight: FontWeight.w400,
              ).copyWith(height: 1.45),
            )
          else if (snapshot != null && snapshot!.hasBuckets) ...[
            if (errorMessage != null && errorMessage!.isNotEmpty) ...[
              _InlineNotice(
                icon: PolyglotIcons.alert,
                color: colors.accentSecondary,
                text: '$errorMessage (showing cached limits)',
              ),
              const SizedBox(height: 10),
            ],
            for (var gi = 0; gi < snapshot!.groups.length; gi++) ...[
              if (gi > 0) ...[
                const SizedBox(height: 12),
                Divider(
                  height: 1,
                  thickness: 1,
                  color: colors.borderSubtle.withValues(alpha: 0.4),
                ),
                const SizedBox(height: 12),
              ],
              _QuotaGroupSection(
                group: snapshot!.groups[gi],
                showHeader: snapshot!.groups.length > 1,
                now: effectiveNow,
              ),
            ],
          ] else if (isLoading)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.7,
                      color: colors.textMuted,
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      'Checking ${adapter.name} subscription limits…',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else if (errorMessage != null && errorMessage!.isNotEmpty)
            _InlineNotice(
              icon: PolyglotIcons.alert,
              color: colors.accentSecondary,
              text: errorMessage!,
            )
          else
            Text(
              'Click Refresh to check current 5-hour and weekly quota windows.',
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 11.5,
                weight: FontWeight.w400,
              ),
            ),
        ],
      ),
    );
  }
}

final class _QuotaGroupSection extends StatelessWidget {
  const _QuotaGroupSection({
    required this.group,
    required this.showHeader,
    required this.now,
  });

  final AgentQuotaGroup group;
  final bool showHeader;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showHeader) ...[
          Row(
            children: [
              Text(
                group.name,
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 11.5,
                  weight: FontWeight.w600,
                ),
              ),
              if (group.modelsSummary != null &&
                  group.modelsSummary!.isNotEmpty) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Tooltip(
                    message: group.modelsSummary!,
                    child: Text(
                      group.modelsSummary!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 10.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 9),
        ],
        for (var i = 0; i < group.buckets.length; i++) ...[
          if (i > 0) const SizedBox(height: 11),
          QuotaBucketRow(bucket: group.buckets[i], now: now),
        ],
      ],
    );
  }
}

final class _InlineNotice extends StatelessWidget {
  const _InlineNotice({
    required this.icon,
    required this.color,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 1),
        child: Icon(icon, size: 13.5, color: color),
      ),
      const SizedBox(width: 7),
      Expanded(
        child: Text(
          text,
          style: PolyglotTypography.uiLabel(
            context.colors.textSecondary,
            size: 11.5,
            weight: FontWeight.w400,
          ).copyWith(height: 1.4),
        ),
      ),
    ],
  );
}

final class _QuotaRefreshChip extends StatefulWidget {
  const _QuotaRefreshChip({
    required this.isLoading,
    required this.compact,
    required this.onTap,
  });

  final bool isLoading;
  final bool compact;
  final VoidCallback? onTap;

  @override
  State<_QuotaRefreshChip> createState() => _QuotaRefreshChipState();
}

final class _QuotaRefreshChipState extends State<_QuotaRefreshChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = widget.onTap != null && !widget.isLoading;
    final radius = BorderRadius.circular(7);
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? widget.onTap : null,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.bgSubtle.withValues(alpha: 0.9),
                  borderRadius: radius,
                ),
              ),
            ),
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: (_hovered && enabled) ? 1.0 : 0.0,
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.bgHover,
                    borderRadius: radius,
                  ),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: widget.compact ? 7 : 9,
                vertical: 5,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.isLoading)
                    SizedBox(
                      width: 11,
                      height: 11,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.6,
                        color: colors.textMuted,
                      ),
                    )
                  else
                    Icon(
                      PolyglotIcons.refresh,
                      size: 12.5,
                      color: colors.textSecondary,
                    ),
                  if (!widget.compact) ...[
                    const SizedBox(width: 5),
                    Text(
                      widget.isLoading ? 'Checking…' : 'Refresh',
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 11.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Per-model auto-compaction budget controls rendered inside `Usage` (`ADR 0004`, `ADR 0009`).
///
/// Follows Polyglot's border-diet Aerospace design language (`SettingsToggleSwitch`,
/// `SettingsFilterChip`, `SettingsTextField`, `SettingsStatusBadge`) and adapts
/// preset tiers to the active model's reported context window while supporting
/// arbitrary custom token (`180k`, `0.5m`) or percentage (`35%`) limits.
final class _AutoCompactionPolicyCard extends StatefulWidget {
  const _AutoCompactionPolicyCard({
    required this.settingsService,
    required this.agentId,
    required this.providerName,
    required this.providerKind,
    this.modelId,
    this.modelLabel,
    this.contextSize = 0,
    this.onPolicyChanged,
  });

  final SettingsService settingsService;
  final String agentId;
  final String providerName;
  final AgentProviderKind providerKind;
  final String? modelId;
  final String? modelLabel;
  final int contextSize;
  final VoidCallback? onPolicyChanged;

  @override
  State<_AutoCompactionPolicyCard> createState() =>
      _AutoCompactionPolicyCardState();
}

final class _AutoCompactionPolicyCardState
    extends State<_AutoCompactionPolicyCard> {
  final TextEditingController _customController = TextEditingController();
  bool _customEditorOpen = false;
  String? _customError;

  @override
  void dispose() {
    _customController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _AutoCompactionPolicyCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.agentId != widget.agentId ||
        oldWidget.modelId != widget.modelId) {
      _customEditorOpen = false;
      _customError = null;
      _customController.clear();
    }
  }

  List<({String label, int? tokens, int? percent, String? tooltip})>
  _buildPresets(AppLocalizations l10n) {
    final ctx = widget.contextSize;
    String? pctTooltip(int pct) {
      if (ctx <= 0) return null;
      final resolved = (ctx * pct / 100).round();
      return '$pct% · ${formatCompactTokens(resolved)} tokens';
    }

    if (ctx >= 500000) {
      return [
        (
          label: l10n.usageAutoCompactPresetNative,
          tokens: null,
          percent: null,
          tooltip: null,
        ),
        (label: '25%', tokens: null, percent: 25, tooltip: pctTooltip(25)),
        (label: '50%', tokens: null, percent: 50, tooltip: pctTooltip(50)),
        (label: '75%', tokens: null, percent: 75, tooltip: pctTooltip(75)),
      ];
    }
    if (ctx > 0) {
      return [
        (
          label: l10n.usageAutoCompactPresetNative,
          tokens: null,
          percent: null,
          tooltip: null,
        ),
        (label: '50%', tokens: null, percent: 50, tooltip: pctTooltip(50)),
        (label: '75%', tokens: null, percent: 75, tooltip: pctTooltip(75)),
        (label: '85%', tokens: null, percent: 85, tooltip: pctTooltip(85)),
      ];
    }
    return [
      (
        label: l10n.usageAutoCompactPresetNative,
        tokens: null,
        percent: null,
        tooltip: null,
      ),
      (label: '25%', tokens: null, percent: 25, tooltip: null),
      (label: '50%', tokens: null, percent: 50, tooltip: null),
      (label: '75%', tokens: null, percent: 75, tooltip: null),
      (label: '200k', tokens: 200000, percent: null, tooltip: null),
    ];
  }

  String _formatPolicyValue(ModelCompactionPolicy policy) {
    if (policy.budgetTokens != null && policy.budgetTokens! > 0) {
      return formatCompactTokens(policy.budgetTokens!);
    }
    if (policy.budgetPercent != null) {
      return '${policy.budgetPercent}%';
    }
    return '';
  }

  Future<void> _savePolicy(ModelCompactionPolicy policy) async {
    await widget.settingsService.update(
      (cur) => cur.withModelCompactionPolicy(
        agentId: widget.agentId,
        modelId: widget.modelId,
        policy: policy,
      ),
    );
    widget.onPolicyChanged?.call();
  }

  Future<void> _submitCustom(AppLocalizations l10n) async {
    final parsed = ModelCompactionPolicy.parseCustomBudget(
      _customController.text,
    );
    if (parsed == null) {
      setState(() => _customError = l10n.usageAutoCompactCustomInvalid);
      return;
    }
    setState(() {
      _customError = null;
      _customEditorOpen = false;
    });
    await _savePolicy(
      ModelCompactionPolicy(
        enabled: true,
        budgetTokens: parsed.tokens,
        budgetPercent: parsed.percent,
        forwardNativeEnv: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final nativeEnvVar = widget.providerKind.nativeAutoCompactEnvVar;
    final displayModel = (widget.modelLabel?.trim().isNotEmpty ?? false)
        ? widget.modelLabel!.trim()
        : ((widget.modelId?.trim().isNotEmpty ?? false)
              ? widget.modelId!.trim()
              : widget.providerName);

    return ListenableBuilder(
      listenable: widget.settingsService,
      builder: (context, _) {
        final policy = widget.settingsService.settings.compactionPolicyFor(
          agentId: widget.agentId,
          modelId: widget.modelId,
        );
        final presets = _buildPresets(l10n);
        final matchesAnyPreset = presets.any((p) {
          if (p.tokens == null && p.percent == null) {
            return !policy.enabled;
          }
          return policy.enabled &&
              policy.budgetTokens == p.tokens &&
              policy.budgetPercent == p.percent;
        });
        final isCustomActive = policy.enabled && !matchesAnyPreset;
        final customLabel = isCustomActive
            ? l10n.usageAutoCompactPresetCustomActive(
                _formatPolicyValue(policy),
              )
            : l10n.usageAutoCompactPresetCustom;

        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              l10n.usageAutoCompactTitle,
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 12,
                                weight: FontWeight.w600,
                              ),
                            ),
                            if (nativeEnvVar != null)
                              Tooltip(
                                message: l10n.usageAutoCompactNativeTooltip(
                                  widget.providerName,
                                  nativeEnvVar,
                                ),
                                child: SettingsStatusBadge(
                                  label: l10n.usageAutoCompactNativeBadge,
                                  tone: SettingsTone.accent,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          l10n.usageAutoCompactSubtitleModel(displayModel),
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11,
                            weight: FontWeight.w400,
                          ).copyWith(height: 1.38),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  SettingsToggleSwitch(
                    value: policy.enabled,
                    onChanged: (val) {
                      if (!val) {
                        setState(() {
                          _customEditorOpen = false;
                          _customError = null;
                        });
                        unawaited(
                          _savePolicy(ModelCompactionPolicy.nativeDefault),
                        );
                        return;
                      }
                      final defaultPercent =
                          (widget.contextSize > 0 &&
                              widget.contextSize < 500000)
                          ? 75
                          : 25;
                      unawaited(
                        _savePolicy(
                          ModelCompactionPolicy(
                            enabled: true,
                            budgetTokens: policy.budgetTokens,
                            budgetPercent:
                                policy.budgetTokens == null &&
                                    policy.budgetPercent == null
                                ? defaultPercent
                                : policy.budgetPercent,
                            forwardNativeEnv: true,
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final preset in presets)
                    SettingsFilterChip(
                      label: preset.label,
                      mono: preset.tokens != null || preset.percent != null,
                      tooltip: preset.tooltip,
                      selected: preset.tokens == null && preset.percent == null
                          ? !policy.enabled
                          : (policy.enabled &&
                                policy.budgetTokens == preset.tokens &&
                                policy.budgetPercent == preset.percent),
                      onTap: () {
                        setState(() {
                          _customEditorOpen = false;
                          _customError = null;
                        });
                        final isNative =
                            preset.tokens == null && preset.percent == null;
                        unawaited(
                          _savePolicy(
                            isNative
                                ? ModelCompactionPolicy.nativeDefault
                                : ModelCompactionPolicy(
                                    enabled: true,
                                    budgetTokens: preset.tokens,
                                    budgetPercent: preset.percent,
                                    forwardNativeEnv: true,
                                  ),
                          ),
                        );
                      },
                    ),
                  SettingsFilterChip(
                    label: customLabel,
                    mono: false,
                    leading: isCustomActive
                        ? Icon(
                            PolyglotIcons.edit,
                            size: 11.5,
                            color: colors.accentPrimary,
                          )
                        : null,
                    selected: isCustomActive || _customEditorOpen,
                    onTap: () {
                      setState(() {
                        _customEditorOpen = !_customEditorOpen;
                        _customError = null;
                        if (_customEditorOpen &&
                            _customController.text.isEmpty &&
                            policy.enabled) {
                          _customController.text = _formatPolicyValue(policy);
                        }
                      });
                    },
                  ),
                ],
              ),
              AnimatedSize(
                duration: PolyglotMotion.normal(context),
                curve: PolyglotMotion.easeOut,
                alignment: Alignment.topCenter,
                child: _customEditorOpen
                    ? Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: SettingsTextField(
                                    controller: _customController,
                                    mono: true,
                                    hintText: l10n.usageAutoCompactCustomHint,
                                    showClear: true,
                                    onChanged: (_) {
                                      if (_customError != null) {
                                        setState(() => _customError = null);
                                      }
                                    },
                                    onSubmitted: (_) =>
                                        unawaited(_submitCustom(l10n)),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                SettingsButton(
                                  label: l10n.usageAutoCompactCustomApply,
                                  variant: SettingsButtonVariant.secondary,
                                  compact: true,
                                  onTap: () => unawaited(_submitCustom(l10n)),
                                ),
                              ],
                            ),
                            if (_customError != null) ...[
                              const SizedBox(height: 5),
                              Text(
                                _customError!,
                                style: PolyglotTypography.uiLabel(
                                  colors.statusDanger,
                                  size: 10.5,
                                ),
                              ),
                            ],
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Accessible aerospace semantic colors for last-turn token makeup categories
/// across both Dark ("Deep Field") and Light ("Flight Manual") themes.
abstract final class TokenMakeupColors {
  static Color input(bool isDark) =>
      isDark ? const Color(0xFF3B82F6) : const Color(0xFF2563EB);

  static Color cached(bool isDark) =>
      isDark ? const Color(0xFF06B6D4) : const Color(0xFF0891B2);

  static Color thought(bool isDark) =>
      isDark ? const Color(0xFFA855F7) : const Color(0xFF7C3AED);

  static Color output(bool isDark) =>
      isDark ? const Color(0xFF22C55E) : const Color(0xFF16A34A);
}

final class _TokenMakeupSegment {
  const _TokenMakeupSegment({
    required this.label,
    required this.count,
    required this.color,
  });

  final String label;
  final int count;
  final Color color;
}

final class _TokenMakeupBreakdown {
  const _TokenMakeupBreakdown({
    required this.uncachedInput,
    required this.cached,
    required this.thought,
    required this.output,
    required this.total,
    required this.segments,
  });

  factory _TokenMakeupBreakdown.fromTurn(
    TokenUsage? turn, {
    required bool isDark,
  }) {
    if (turn == null) {
      return const _TokenMakeupBreakdown(
        uncachedInput: 0,
        cached: 0,
        thought: 0,
        output: 0,
        total: 0,
        segments: [],
      );
    }

    int nonNeg(int? v) => (v == null || v <= 0) ? 0 : v;

    final rawInput = nonNeg(turn.inputTokens);
    final cached =
        nonNeg(turn.cachedReadTokens) + nonNeg(turn.cachedWriteTokens);
    final thought = nonNeg(turn.thoughtTokens);
    final output = nonNeg(turn.outputTokens);
    final reportedTotal = nonNeg(turn.totalTokens);

    // Some ACP servers (e.g. OpenAI/Codex/Gemini) include cached tokens inside
    // `inputTokens`, whereas others report `inputTokens` as already uncached.
    // Deduce cleanly using `totalTokens` so cached tokens are never double-counted.
    final sumIfExclusive = rawInput + cached + thought + output;
    final sumIfInclusive = rawInput + thought + output;
    final inputIncludesCached =
        reportedTotal > 0 &&
        cached > 0 &&
        rawInput >= cached &&
        (sumIfInclusive - reportedTotal).abs() <
            (sumIfExclusive - reportedTotal).abs();
    final uncachedInput = inputIncludesCached ? rawInput - cached : rawInput;
    final total = uncachedInput + cached + thought + output;

    final segments = <_TokenMakeupSegment>[
      if (uncachedInput > 0)
        _TokenMakeupSegment(
          label: 'Input',
          count: uncachedInput,
          color: TokenMakeupColors.input(isDark),
        ),
      if (cached > 0)
        _TokenMakeupSegment(
          label: 'Cached',
          count: cached,
          color: TokenMakeupColors.cached(isDark),
        ),
      if (thought > 0)
        _TokenMakeupSegment(
          label: 'Thought',
          count: thought,
          color: TokenMakeupColors.thought(isDark),
        ),
      if (output > 0)
        _TokenMakeupSegment(
          label: 'Output',
          count: output,
          color: TokenMakeupColors.output(isDark),
        ),
    ];

    return _TokenMakeupBreakdown(
      uncachedInput: uncachedInput,
      cached: cached,
      thought: thought,
      output: output,
      total: total,
      segments: segments,
    );
  }

  final int uncachedInput;
  final int cached;
  final int thought;
  final int output;
  final int total;
  final List<_TokenMakeupSegment> segments;

  bool get hasSegments => total > 0 && segments.isNotEmpty;

  String formatPercent(int count) {
    if (total <= 0) return '0%';
    if (count == total) return '100%';
    final pct = (count * 100.0) / total;
    if (pct < 0.1) return '<0.1%';
    return '${pct.toStringAsFixed(1)}%';
  }

  String segmentTooltip(_TokenMakeupSegment segment) =>
      '${segment.label}: ${formatCompactTokens(segment.count)} (${formatPercent(segment.count)})';

  String contextTooltip({
    required int contextUsed,
    required int contextSize,
    required double fraction,
  }) =>
      'Context: ${formatCompactTokens(contextUsed)} / ${formatCompactTokens(contextSize)} (${(fraction * 100).round()}%)\n'
      '${segments.map(segmentTooltip).join('\n')}';
}

/// Current session context window and last-turn token breakdown card shown in
/// the Right Context Panel → `Usage` tab.
final class SessionTokenUsageCard extends StatelessWidget {
  const SessionTokenUsageCard({
    super.key,
    required this.usage,
    this.activeModelLabel,
    this.isBusy = false,
    this.onCompact,
  });

  final SessionUsage usage;
  final String? activeModelLabel;
  final bool isBusy;
  final VoidCallback? onCompact;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final l10n = context.l10n;
    final denom = usage.effectiveDenominator;
    final hasContext = denom > 0;
    final pendingRefresh = usage.contextUsagePendingRefresh;
    final fraction = (hasContext && !pendingRefresh)
        ? (usage.contextUsed / denom).clamp(0.0, 1.0)
        : 0.0;
    final fillColor = pendingRefresh
        ? colors.statusOk
        : (fraction >= 0.9
              ? colors.statusDanger
              : (fraction >= 0.7 ? colors.accentSecondary : colors.statusOk));
    final TokenUsage? turn = usage.lastTurnUsage;
    final makeup = _TokenMakeupBreakdown.fromTurn(turn, isDark: isDark);

    Widget buildContextProgressBar() {
      final bar = ClipRRect(
        borderRadius: BorderRadius.circular(99),
        child: SizedBox(
          height: 5,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(
                color: isDark
                    ? colors.bgCanvas.withValues(alpha: 0.72)
                    : colors.borderSubtle.withValues(alpha: 0.65),
              ),
              TweenAnimationBuilder<double>(
                tween: Tween<double>(end: fraction),
                duration: PolyglotMotion.normal(context),
                curve: PolyglotMotion.easeOut,
                builder: (context, value, _) => FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: value.clamp(0.0, 1.0),
                  child: makeup.hasSegments
                      ? ClipRRect(
                          borderRadius: BorderRadius.circular(99),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final seg in makeup.segments)
                                Expanded(
                                  flex: seg.count,
                                  child: ColoredBox(color: seg.color),
                                ),
                            ],
                          ),
                        )
                      : DecoratedBox(
                          decoration: BoxDecoration(
                            color: fillColor,
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      );

      if (!makeup.hasSegments) return bar;
      return Tooltip(
        message: makeup.contextTooltip(
          contextUsed: usage.contextUsed,
          contextSize: usage.contextSize,
          fraction: fraction,
        ),
        waitDuration: const Duration(milliseconds: 250),
        child: bar,
      );
    }

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              if (hasContext)
                OrbitalContextRing(fraction: fraction, size: 22)
              else
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: colors.textMuted.withValues(alpha: 0.35),
                      width: 1.8,
                    ),
                  ),
                ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      usage.hasEffectiveCompactLimit
                          ? 'Context budget'
                          : 'Context window',
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      pendingRefresh
                          ? '${l10n.statusBarCompactedPendingRefresh}'
                                '${hasContext ? ' · ${formatCompactTokens(denom)}' : ''}'
                          : (hasContext
                                ? '${formatCompactTokens(usage.contextUsed)} / ${formatCompactTokens(denom)} tokens'
                                      '${usage.hasEffectiveCompactLimit ? ' (cap ${formatCompactTokens(usage.contextSize)})' : ''}'
                                : (activeModelLabel != null
                                      ? '$activeModelLabel · awaiting prompt'
                                      : 'No tokens recorded yet')),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.mono(
                        colors.textMuted,
                        size: 11,
                      ),
                    ),
                  ],
                ),
              ),
              if (hasContext) ...[
                const SizedBox(width: 8),
                Text(
                  pendingRefresh ? '--' : '${(fraction * 100).round()}%',
                  style: PolyglotTypography.mono(
                    pendingRefresh ? colors.textMuted : fillColor,
                    size: 12.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
          if (hasContext) ...[
            const SizedBox(height: 10),
            buildContextProgressBar(),
          ],
          if (usage.displayTps != null ||
              usage.displayCacheHitRatio != null ||
              usage.lastTurnTtftMs != null ||
              onCompact != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (usage.displayCacheHitRatio != null)
                  _TokenMetricPill(
                    dotColor: TokenMakeupColors.cached(isDark),
                    label: 'Cache hit',
                    value: '${(usage.displayCacheHitRatio! * 100).round()}%',
                  ),
                if (usage.displayTps != null)
                  _TokenMetricPill(
                    dotColor: colors.accentPrimary,
                    label: usage.isLiveTpsEstimate ? 'Live TPS' : 'TPS',
                    value:
                        '${usage.isLiveTpsEstimate ? '~' : ''}${usage.displayTps!.toStringAsFixed(1)}/s',
                  ),
                if (usage.lastTurnTtftMs != null)
                  _TokenMetricPill(
                    label: 'TTFT',
                    value: formatTurnDuration(usage.lastTurnTtftMs!),
                  ),
                if (onCompact != null)
                  SettingsButton(
                    label: usage.compactionInProgress
                        ? context.l10n.statusBarCompacting
                        : context.l10n.statusBarCompactAction,
                    icon: PolyglotIcons.compact,
                    variant: SettingsButtonVariant.quiet,
                    compact: true,
                    loading: usage.compactionInProgress,
                    tooltip: usage.compactionInProgress
                        ? context.l10n.statusBarCompactTooltipRunning
                        : (isBusy
                              ? context.l10n.statusBarCompactTooltipBusy
                              : context.l10n.statusBarCompactTooltipReady),
                    onTap: (!isBusy && !usage.compactionInProgress)
                        ? onCompact
                        : null,
                  ),
              ],
            ),
          ],
          if (turn != null) ...[
            const SizedBox(height: 12),
            Text(
              'LAST TURN TOKENS',
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 10,
                weight: FontWeight.w600,
              ).copyWith(letterSpacing: 0.7),
            ),
            const SizedBox(height: 7),
            if (makeup.hasSegments) ...[
              _TokenMakeupBar(
                breakdown: makeup,
                separatorColor: colors.bgElevated,
              ),
              const SizedBox(height: 8),
            ],
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (turn.inputTokens != null)
                  _TokenMetricPill(
                    dotColor: TokenMakeupColors.input(isDark),
                    label: 'In',
                    value: formatCompactTokens(makeup.uncachedInput),
                  ),
                if (turn.outputTokens != null)
                  _TokenMetricPill(
                    dotColor: TokenMakeupColors.output(isDark),
                    label: 'Out',
                    value: formatCompactTokens(makeup.output),
                  ),
                if (makeup.cached > 0)
                  _TokenMetricPill(
                    dotColor: TokenMakeupColors.cached(isDark),
                    label: 'Cached',
                    value: formatCompactTokens(makeup.cached),
                  ),
                if (makeup.thought > 0)
                  _TokenMetricPill(
                    dotColor: TokenMakeupColors.thought(isDark),
                    label: 'Thought',
                    value: formatCompactTokens(makeup.thought),
                  ),
                if (turn.totalTokens != null)
                  _TokenMetricPill(
                    label: 'Total',
                    value: formatCompactTokens(turn.totalTokens!),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

final class _TokenMakeupBar extends StatefulWidget {
  const _TokenMakeupBar({
    required this.breakdown,
    required this.separatorColor,
  });

  final _TokenMakeupBreakdown breakdown;
  final Color separatorColor;

  @override
  State<_TokenMakeupBar> createState() => _TokenMakeupBarState();
}

final class _TokenMakeupBarState extends State<_TokenMakeupBar> {
  int? _hoveredIndex;

  @override
  void didUpdateWidget(covariant _TokenMakeupBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_hoveredIndex != null &&
        _hoveredIndex! >= widget.breakdown.segments.length) {
      _hoveredIndex = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final segments = widget.breakdown.segments;
    final total = widget.breakdown.total;
    if (segments.isEmpty || total <= 0) return const SizedBox.shrink();

    return ClipRRect(
      borderRadius: BorderRadius.circular(99),
      child: SizedBox(
        height: 7,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth = constraints.maxWidth;
            if (!maxWidth.isFinite || maxWidth <= 0) {
              return const SizedBox.shrink();
            }

            const gapWidth = 1.5;
            final gapCount = segments.length - 1;
            final effectiveGap =
                gapCount > 0 && maxWidth > gapCount * gapWidth + segments.length
                ? gapWidth
                : 0.0;
            final available = (maxWidth - gapCount * effectiveGap).clamp(
              0.0,
              double.infinity,
            );

            final widths = <double>[
              for (final seg in segments) available * (seg.count / total),
            ];

            // Guarantee a small hoverable sliver (4px) for tiny non-zero
            // categories (e.g. 0.5% Thought / 0.9% Output) when space allows.
            const minSliver = 4.0;
            if (segments.length > 1 &&
                available >= segments.length * minSliver) {
              var deficit = 0.0;
              var surplus = 0.0;
              for (var i = 0; i < widths.length; i++) {
                if (widths[i] < minSliver) {
                  deficit += minSliver - widths[i];
                  widths[i] = minSliver;
                } else {
                  surplus += widths[i] - minSliver;
                }
              }
              if (deficit > 0 && surplus > 0) {
                for (var i = 0; i < widths.length; i++) {
                  final extra = widths[i] - minSliver;
                  if (extra > 0) {
                    widths[i] -= deficit * (extra / surplus);
                  }
                }
              }
            }

            Widget buildSegment(int index) {
              final seg = segments[index];
              final dimmed = _hoveredIndex != null && _hoveredIndex != index;
              return Tooltip(
                message: widget.breakdown.segmentTooltip(seg),
                waitDuration: const Duration(milliseconds: 200),
                child: MouseRegion(
                  onEnter: (_) => setState(() => _hoveredIndex = index),
                  onExit: (_) {
                    if (_hoveredIndex == index) {
                      setState(() => _hoveredIndex = null);
                    }
                  },
                  child: AnimatedOpacity(
                    opacity: dimmed ? 0.52 : 1.0,
                    duration: PolyglotMotion.fast(context),
                    curve: PolyglotMotion.easeOut,
                    child: ColoredBox(color: seg.color),
                  ),
                ),
              );
            }

            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < segments.length; i++) ...[
                  if (i > 0 && effectiveGap > 0)
                    SizedBox(
                      width: effectiveGap,
                      child: ColoredBox(color: widget.separatorColor),
                    ),
                  if (i == segments.length - 1)
                    Expanded(child: buildSegment(i))
                  else
                    SizedBox(width: widths[i], child: buildSegment(i)),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

final class _TokenMetricPill extends StatelessWidget {
  const _TokenMetricPill({
    required this.label,
    required this.value,
    this.dotColor,
  });

  final String label;
  final String value;
  final Color? dotColor;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dotColor != null) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: dotColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 10.5,
              weight: FontWeight.w500,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            value,
            style: PolyglotTypography.mono(
              colors.textPrimary,
              size: 11,
              weight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

/// Complete Right Context Panel `Usage` view: shows current session token &
/// context utilization alongside the active provider's 5-hour / weekly limits.
final class ContextUsageTab extends StatelessWidget {
  const ContextUsageTab({
    super.key,
    required this.agentRegistry,
    this.session,
    this.settingsService,
    this.onCompact,
    this.onCompactionPolicyChanged,
    this.onOpenAllUsage,
  });

  final AgentRegistry? agentRegistry;
  final SessionSnapshot? session;
  final SettingsService? settingsService;
  final VoidCallback? onCompact;
  final VoidCallback? onCompactionPolicyChanged;
  final VoidCallback? onOpenAllUsage;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final registry = agentRegistry;
    final activeAgentId =
        session?.agentProfileId ?? registry?.defaultAgentId ?? 'agy';
    final adapter = registry?.adapterById(activeAgentId);

    Widget buildContent() {
      final quota = registry?.quotaFor(activeAgentId);
      final loading = registry?.isLoadingQuota(activeAgentId) ?? false;
      final error = registry?.quotaErrorFor(activeAgentId);
      final tierLabel =
          session?.activeTierLabel ?? registry?.tierLabelFor(activeAgentId);
      final activeModelLabel =
          session?.modelConfigOption?.currentLabel ??
          session?.models?.currentModelId;

      return SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'CURRENT SESSION',
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 10,
                weight: FontWeight.w600,
              ).copyWith(letterSpacing: 0.7),
            ),
            const SizedBox(height: 8),
            SessionTokenUsageCard(
              usage: session?.usage ?? const SessionUsage(),
              activeModelLabel: activeModelLabel,
              isBusy: session?.isBusy ?? false,
              onCompact: session != null ? onCompact : null,
            ),
            if (settingsService != null) ...[
              const SizedBox(height: 14),
              _AutoCompactionPolicyCard(
                settingsService: settingsService!,
                agentId: activeAgentId,
                providerName: adapter?.profile.name ?? activeAgentId,
                providerKind:
                    adapter?.profile.providerKind ??
                    AgentProviderKind.fromWire(activeAgentId),
                modelId:
                    session?.modelConfigOption?.currentValue ??
                    session?.models?.currentModelId,
                modelLabel: activeModelLabel,
                contextSize: session?.usage.contextSize ?? 0,
                onPolicyChanged: onCompactionPolicyChanged,
              ),
            ],
            if (adapter != null) ...[
              const SizedBox(height: 18),
              Text(
                'ACCOUNT LIMITS',
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 10,
                  weight: FontWeight.w600,
                ).copyWith(letterSpacing: 0.7),
              ),
              const SizedBox(height: 8),
              ProviderQuotaCard(
                adapter: adapter,
                snapshot: quota,
                isLoading: loading,
                tierLabel: tierLabel,
                errorMessage: error,
                compact: true,
                onRefresh: () => registry?.refreshQuota(
                  adapter.id,
                  force: true,
                  workingDirectory: session?.workspacePath,
                ),
              ),
            ],
            if (onOpenAllUsage != null) ...[
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: _ViewAllProvidersLink(onTap: onOpenAllUsage!),
              ),
            ],
          ],
        ),
      );
    }

    if (registry == null) return buildContent();
    return ListenableBuilder(
      listenable: registry,
      builder: (context, _) => buildContent(),
    );
  }
}

final class _ViewAllProvidersLink extends StatefulWidget {
  const _ViewAllProvidersLink({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_ViewAllProvidersLink> createState() => _ViewAllProvidersLinkState();
}

final class _ViewAllProvidersLinkState extends State<_ViewAllProvidersLink> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(6);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: _hovered ? 1.0 : 0.0,
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.bgHover,
                    borderRadius: radius,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'View all providers in Settings',
                    style: PolyglotTypography.uiLabel(
                      _hovered ? colors.textPrimary : colors.textSecondary,
                      size: 11.5,
                      weight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    PolyglotIcons.chevronRight,
                    size: 13.5,
                    color: _hovered ? colors.textPrimary : colors.textMuted,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
