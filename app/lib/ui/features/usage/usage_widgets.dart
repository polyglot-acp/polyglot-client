import 'dart:async';

import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_adapter.dart';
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

/// Opens a lightweight confirmation popover/dialog with an optional focus
/// instructions input before triggering irreversible session compaction
/// (`ADR 0009 v2`).
Future<void> showCompactConfirmPopover(
  BuildContext context, {
  required void Function({String? instructions}) onConfirm,
}) async {
  final result = await showDialog<String?>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.28),
    builder: (_) => const _CompactConfirmDialog(),
  );
  if (result != null) {
    onConfirm(instructions: result.isEmpty ? null : result);
  }
}

final class _CompactConfirmDialog extends StatefulWidget {
  const _CompactConfirmDialog();

  @override
  State<_CompactConfirmDialog> createState() => _CompactConfirmDialogState();
}

final class _CompactConfirmDialogState extends State<_CompactConfirmDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          key: const ValueKey<String>('compact-confirm-popover'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.7),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.22),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    PolyglotIcons.compact,
                    size: 16,
                    color: colors.accentPrimary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.compactPopoverTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 13.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                l10n.compactPopoverSubtitle,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 12,
                  weight: FontWeight.w400,
                ).copyWith(height: 1.42),
              ),
              const SizedBox(height: 12),
              SettingsTextField(
                key: const ValueKey<String>('compact-popover-instructions'),
                controller: _controller,
                hintText: l10n.compactPopoverInstructionsHint,
                showClear: true,
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  SettingsButton(
                    key: const ValueKey<String>('compact-popover-cancel'),
                    label: l10n.commonCancel,
                    variant: SettingsButtonVariant.quiet,
                    compact: true,
                    onTap: () => Navigator.of(context).pop(null),
                  ),
                  const SizedBox(width: 8),
                  SettingsButton(
                    key: const ValueKey<String>('compact-popover-confirm'),
                    label: l10n.compactPopoverConfirm,
                    icon: PolyglotIcons.compact,
                    variant: SettingsButtonVariant.primary,
                    compact: true,
                    onTap: _submit,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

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
String _formatCompactionPolicyBudget(ModelCompactionPolicy policy) {
  if (policy.budgetTokens != null && policy.budgetTokens! > 0) {
    return formatCompactTokens(policy.budgetTokens!);
  }
  if (policy.budgetPercent != null) {
    return '${policy.budgetPercent}%';
  }
  return '';
}

/// Compact, read-only Auto-Compact summary card shown inside the Right Context
/// Panel `Usage` tab (`ADR 0009 v2`), with a one-click jump to `Settings → Usage`.
final class _ActiveAutoCompactSummaryCard extends StatelessWidget {
  const _ActiveAutoCompactSummaryCard({
    required this.settingsService,
    required this.agentId,
    required this.providerName,
    this.modelId,
    this.modelLabel,
    this.isRemoteMirror = false,
    this.nativeAutoCompactEnvVar,
    this.onManageInSettings,
  });

  final SettingsService settingsService;
  final String agentId;
  final String providerName;
  final String? modelId;
  final String? modelLabel;
  final bool isRemoteMirror;
  final String? nativeAutoCompactEnvVar;
  final VoidCallback? onManageInSettings;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final displayModel = (modelLabel?.trim().isNotEmpty ?? false)
        ? modelLabel!.trim()
        : ((modelId?.trim().isNotEmpty ?? false)
              ? modelId!.trim()
              : providerName);

    return ListenableBuilder(
      listenable: settingsService,
      builder: (context, _) {
        final policy = isRemoteMirror
            ? ModelCompactionPolicy.nativeDefault
            : settingsService.settings.compactionPolicyFor(
                agentId: agentId,
                modelId: modelId,
              );
        final modeLabel = isRemoteMirror
            ? l10n.usageAutoCompactRemoteHint
            : (policy.enabled && policy.hasConfiguredBudget
                  ? l10n.usageAutoCompactPresetCustomActive(
                      _formatCompactionPolicyBudget(policy),
                    )
                  : l10n.usageAutoCompactModeNative);

        return Container(
          key: const ValueKey<String>('active-auto-compact-summary-card'),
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
                children: [
                  Expanded(
                    child: Wrap(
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
                        if (!isRemoteMirror &&
                            nativeAutoCompactEnvVar != null &&
                            nativeAutoCompactEnvVar!.isNotEmpty)
                          Tooltip(
                            message: l10n.usageAutoCompactNativeTooltip(
                              providerName,
                              nativeAutoCompactEnvVar!,
                            ),
                            child: SettingsStatusBadge(
                              label: l10n.usageAutoCompactNativeBadge,
                              tone: SettingsTone.accent,
                            ),
                          ),
                      ],
                    ),
                  ),
                  SettingsStatusBadge(
                    label: modeLabel,
                    tone:
                        (!isRemoteMirror &&
                            policy.enabled &&
                            policy.hasConfiguredBudget)
                        ? SettingsTone.accent
                        : SettingsTone.neutral,
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                isRemoteMirror
                    ? '$providerName · $displayModel'
                    : l10n.usageAutoCompactSubtitleModel(displayModel),
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11,
                  weight: FontWeight.w400,
                ).copyWith(height: 1.38),
              ),
              if (!isRemoteMirror && onManageInSettings != null) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: SettingsButton(
                    key: const ValueKey<String>('usage-manage-compaction-btn'),
                    label: l10n.usageAutoCompactManageAction,
                    icon: PolyglotIcons.settings,
                    variant: SettingsButtonVariant.quiet,
                    compact: true,
                    onTap: onManageInSettings,
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Centralized per-model auto-compaction management section hosted inside
/// `Settings → Usage` (`ADR 0009 v2`).
final class AutoCompactionSettingsSection extends StatefulWidget {
  const AutoCompactionSettingsSection({
    super.key,
    required this.settingsService,
    required this.agentRegistry,
    this.nativeAutoCompactEnvVarFor,
    this.onPoliciesChanged,
  });

  final SettingsService settingsService;
  final AgentRegistry agentRegistry;
  final String? Function(String agentId)? nativeAutoCompactEnvVarFor;
  final VoidCallback? onPoliciesChanged;

  @override
  State<AutoCompactionSettingsSection> createState() =>
      _AutoCompactionSettingsSectionState();
}

final class _AutoCompactionSettingsSectionState
    extends State<AutoCompactionSettingsSection> {
  static const List<({String label, int? tokens, int? percent})> _presets = [
    (label: '25%', tokens: null, percent: 25),
    (label: '50%', tokens: null, percent: 50),
    (label: '75%', tokens: null, percent: 75),
    (label: '200k', tokens: 200000, percent: null),
  ];

  String? _editingKey;
  final TextEditingController _customController = TextEditingController();
  String? _customError;

  @override
  void dispose() {
    _customController.dispose();
    super.dispose();
  }

  List<({String agentId, String agentName, String modelId, String modelLabel})>
  _discoverKnownModels() {
    final out =
        <
          ({
            String agentId,
            String agentName,
            String modelId,
            String modelLabel,
          })
        >[];
    final seen = <String>{};
    for (final adapter in widget.agentRegistry.adapters) {
      final caps = widget.agentRegistry.capabilitiesFor(adapter.id);
      if (caps == null) continue;
      for (final opt in caps.configOptions) {
        final isModel =
            opt.category?.toLowerCase() == 'model' ||
            opt.id.toLowerCase() == 'model';
        if (!isModel) continue;
        for (final choice in opt.options) {
          final key = AppSettings.compactionModelKey(adapter.id, choice.value);
          if (seen.add(key)) {
            out.add((
              agentId: adapter.id,
              agentName: adapter.profile.name,
              modelId: choice.value,
              modelLabel: choice.name.trim().isNotEmpty
                  ? choice.name.trim()
                  : choice.value,
            ));
          }
        }
      }
    }
    return out;
  }

  Future<void> _saveModelPolicy({
    required String agentId,
    required String modelId,
    required ModelCompactionPolicy policy,
  }) async {
    await widget.settingsService.update(
      (cur) => cur.withModelCompactionPolicy(
        agentId: agentId,
        modelId: modelId,
        policy: policy,
      ),
    );
    widget.onPoliciesChanged?.call();
  }

  Future<void> _removePolicyKey(String key) async {
    if (_editingKey == key) {
      setState(() {
        _editingKey = null;
        _customError = null;
        _customController.clear();
      });
    }
    await widget.settingsService.update(
      (cur) => cur.withoutModelCompactionPolicy(key),
    );
    widget.onPoliciesChanged?.call();
  }

  Future<void> _submitCustomFor({
    required String agentId,
    required String modelId,
    required AppLocalizations l10n,
  }) async {
    final parsed = ModelCompactionPolicy.parseCustomBudget(
      _customController.text,
    );
    if (parsed == null) {
      setState(() => _customError = l10n.usageAutoCompactCustomInvalid);
      return;
    }
    setState(() {
      _customError = null;
      _editingKey = null;
      _customController.clear();
    });
    await _saveModelPolicy(
      agentId: agentId,
      modelId: modelId,
      policy: ModelCompactionPolicy(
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
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.settingsService,
        widget.agentRegistry,
      ]),
      builder: (context, _) {
        final policies = widget.settingsService.settings.modelCompactionPolicies;
        final knownModels = _discoverKnownModels();
        final unconfiguredModels = knownModels
            .where(
              (m) => !policies.containsKey(
                AppSettings.compactionModelKey(m.agentId, m.modelId),
              ),
            )
            .toList(growable: false);
        final modelLabelByKey = <String, String>{
          for (final m in knownModels)
            AppSettings.compactionModelKey(m.agentId, m.modelId):
                '${m.agentName} · ${m.modelLabel}',
        };
        final sortedKeys = policies.keys.toList()..sort();

        return Column(
          key: const ValueKey<String>('settings-auto-compaction-section'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  l10n.usageAutoCompactSettingsHeading,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 10.5,
                    weight: FontWeight.w600,
                  ).copyWith(letterSpacing: 0.7),
                ),
                const Spacer(),
                if (unconfiguredModels.isNotEmpty)
                  PopupMenuButton<
                    ({
                      String agentId,
                      String agentName,
                      String modelId,
                      String modelLabel,
                    })
                  >(
                    tooltip: l10n.usageAutoCompactSettingsAddModel,
                    onSelected: (picked) {
                      unawaited(
                        _saveModelPolicy(
                          agentId: picked.agentId,
                          modelId: picked.modelId,
                          policy: const ModelCompactionPolicy(
                            enabled: true,
                            budgetPercent: 50,
                            forwardNativeEnv: true,
                          ),
                        ),
                      );
                    },
                    itemBuilder: (ctx) => [
                      for (final m in unconfiguredModels)
                        PopupMenuItem(
                          value: m,
                          child: Text(
                            '${m.agentName} · ${m.modelLabel}',
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 12,
                            ),
                          ),
                        ),
                    ],
                    child: IgnorePointer(
                      child: SettingsButton(
                        key: const ValueKey<String>(
                          'settings-add-compaction-model-btn',
                        ),
                        label: l10n.usageAutoCompactSettingsAddModel,
                        icon: PolyglotIcons.newSession,
                        variant: SettingsButtonVariant.quiet,
                        compact: true,
                        onTap: () {},
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              l10n.usageAutoCompactSettingsSubtitle,
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 11.5,
                weight: FontWeight.w400,
              ).copyWith(height: 1.4),
            ),
            const SizedBox(height: 12),
            if (sortedKeys.isEmpty)
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: colors.bgElevated,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  l10n.usageAutoCompactSettingsEmpty,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                  ),
                ),
              )
            else
              for (var i = 0; i < sortedKeys.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                _buildPolicyRow(
                  context,
                  colors: colors,
                  l10n: l10n,
                  keyStr: sortedKeys[i],
                  policy: policies[sortedKeys[i]]!,
                  displayLabel: modelLabelByKey[sortedKeys[i]],
                ),
              ],
          ],
        );
      },
    );
  }

  Widget _buildPolicyRow(
    BuildContext context, {
    required PolyglotColors colors,
    required AppLocalizations l10n,
    required String keyStr,
    required ModelCompactionPolicy policy,
    String? displayLabel,
  }) {
    final parts = AppSettings.parseCompactionModelKey(keyStr);
    final agentId = parts.agentId;
    final modelId = parts.modelId;
    final adapter = widget.agentRegistry.adapterById(agentId);
    final providerName = adapter?.profile.name ?? agentId;
    final title =
        displayLabel ??
        (modelId != null ? '$providerName · $modelId' : providerName);
    final nativeEnvVar = widget.nativeAutoCompactEnvVarFor?.call(agentId);
    final isEditingCustom = _editingKey == keyStr;
    final matchesPreset = _presets.any(
      (p) => policy.budgetTokens == p.tokens && policy.budgetPercent == p.percent,
    );
    final customLabel = (policy.hasConfiguredBudget && !matchesPreset)
        ? l10n.usageAutoCompactPresetCustomActive(
            _formatCompactionPolicyBudget(policy),
          )
        : l10n.usageAutoCompactPresetCustom;

    return Container(
      key: ValueKey<String>('compaction-policy-row-$keyStr'),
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
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      title,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                    if (nativeEnvVar != null && nativeEnvVar.isNotEmpty)
                      Tooltip(
                        message: l10n.usageAutoCompactNativeTooltip(
                          providerName,
                          nativeEnvVar,
                        ),
                        child: SettingsStatusBadge(
                          label: l10n.usageAutoCompactNativeBadge,
                          tone: SettingsTone.accent,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SettingsStatusBadge(
                label: (policy.enabled && policy.hasConfiguredBudget)
                    ? l10n.usageAutoCompactModeCustom
                    : l10n.usageAutoCompactModeNative,
                tone: (policy.enabled && policy.hasConfiguredBudget)
                    ? SettingsTone.accent
                    : SettingsTone.neutral,
              ),
              const SizedBox(width: 8),
              SettingsToggleSwitch(
                value: policy.enabled,
                onChanged: modelId == null
                    ? null
                    : (val) {
                        if (!val) {
                          // Preserve saved custom threshold when switching back to Provider native.
                          unawaited(
                            _saveModelPolicy(
                              agentId: agentId,
                              modelId: modelId,
                              policy: policy.copyWith(enabled: false),
                            ),
                          );
                          return;
                        }
                        unawaited(
                          _saveModelPolicy(
                            agentId: agentId,
                            modelId: modelId,
                            policy: policy.hasConfiguredBudget
                                ? policy.copyWith(enabled: true)
                                : policy.copyWith(
                                    enabled: true,
                                    budgetPercent: 50,
                                    clearBudgetTokens: true,
                                  ),
                          ),
                        );
                      },
              ),
              const SizedBox(width: 6),
              SettingsButton(
                label: l10n.usageAutoCompactSettingsRemove,
                variant: SettingsButtonVariant.quiet,
                compact: true,
                onTap: () => unawaited(_removePolicyKey(keyStr)),
              ),
            ],
          ),
          if (modelId != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final preset in _presets)
                  SettingsFilterChip(
                    label: preset.label,
                    mono: true,
                    selected:
                        policy.enabled &&
                        policy.budgetTokens == preset.tokens &&
                        policy.budgetPercent == preset.percent,
                    onTap: () {
                      setState(() {
                        if (_editingKey == keyStr) _editingKey = null;
                        _customError = null;
                      });
                      unawaited(
                        _saveModelPolicy(
                          agentId: agentId,
                          modelId: modelId,
                          policy: ModelCompactionPolicy(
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
                  selected:
                      (policy.enabled &&
                          policy.hasConfiguredBudget &&
                          !matchesPreset) ||
                      isEditingCustom,
                  onTap: () {
                    setState(() {
                      if (isEditingCustom) {
                        _editingKey = null;
                        _customError = null;
                      } else {
                        _editingKey = keyStr;
                        _customError = null;
                        _customController.text = _formatCompactionPolicyBudget(
                          policy,
                        );
                      }
                    });
                  },
                ),
              ],
            ),
            if (isEditingCustom) ...[
              const SizedBox(height: 10),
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
                      onSubmitted: (_) => unawaited(
                        _submitCustomFor(
                          agentId: agentId,
                          modelId: modelId,
                          l10n: l10n,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  SettingsButton(
                    label: l10n.usageAutoCompactCustomApply,
                    variant: SettingsButtonVariant.secondary,
                    compact: true,
                    onTap: () => unawaited(
                      _submitCustomFor(
                        agentId: agentId,
                        modelId: modelId,
                        l10n: l10n,
                      ),
                    ),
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
          ],
        ],
      ),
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
    required int effectiveDenominator,
    required int rawContextSize,
    required double fraction,
    required bool hasBudget,
    required bool pendingRefresh,
    required AppLocalizations l10n,
  }) {
    final usedText = pendingRefresh ? '--' : formatCompactTokens(contextUsed);
    final denomText = formatCompactTokens(effectiveDenominator);
    final pctText = '${(fraction * 100).round()}';
    final lines = <String>[
      if (pendingRefresh) l10n.statusBarCompactedPendingRefresh,
      if (hasBudget)
        pendingRefresh
            ? l10n.statusBarTooltipBudgetPending(denomText)
            : l10n.statusBarTooltipBudget(usedText, denomText, pctText)
      else if (pendingRefresh && rawContextSize > 0)
        l10n.statusBarTooltipCapacityPending(
          formatCompactTokens(rawContextSize),
        )
      else if (!pendingRefresh)
        l10n.statusBarTooltipCapacity(usedText, denomText, pctText),
      if (hasBudget && rawContextSize > 0)
        pendingRefresh
            ? l10n.statusBarTooltipCapacityPending(
                formatCompactTokens(rawContextSize),
              )
            : l10n.statusBarTooltipCapacity(
                usedText,
                formatCompactTokens(rawContextSize),
                ((contextUsed / rawContextSize).clamp(0.0, 1.0) * 100)
                    .toStringAsFixed(1),
              ),
      ...segments.map(segmentTooltip),
    ];
    return lines.join('\n');
  }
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
  final void Function({String? instructions})? onCompact;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final l10n = context.l10n;
    final denom = usage.effectiveDenominator;
    final hasContext = usage.hasContextWindow;
    final pendingRefresh = usage.contextUsagePendingRefresh;
    final fraction = usage.effectiveFraction;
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

      if (!hasContext) return bar;
      return Tooltip(
        message: makeup.contextTooltip(
          contextUsed: usage.contextUsed,
          effectiveDenominator: denom,
          rawContextSize: usage.contextSize,
          fraction: fraction,
          hasBudget: usage.hasEffectiveCompactLimit,
          pendingRefresh: pendingRefresh,
          l10n: l10n,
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
                          ? l10n.usageContextBudgetLabel
                          : l10n.usageContextWindowLabel,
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
                                ? '${formatCompactTokens(usage.contextUsed)} / ${formatCompactTokens(denom)}'
                                      '${usage.hasEffectiveCompactLimit && usage.contextSize > 0 ? ' (${formatCompactTokens(usage.contextSize)})' : ''}'
                                : (activeModelLabel != null
                                      ? l10n.usageAwaitingPrompt(
                                          activeModelLabel!,
                                        )
                                      : l10n.usageNoTokensYet)),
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
                  usage.formattedPercentLabel,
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
                    label: l10n.usageMetricCacheHit,
                    value: '${(usage.displayCacheHitRatio! * 100).round()}%',
                  ),
                if (usage.displayTps != null)
                  _TokenMetricPill(
                    dotColor: colors.accentPrimary,
                    label: usage.isLiveTpsEstimate
                        ? l10n.usageMetricLiveTps
                        : l10n.usageMetricTps,
                    value:
                        '${usage.isLiveTpsEstimate ? '~' : ''}${usage.displayTps!.toStringAsFixed(1)}/s',
                  ),
                if (usage.lastTurnTtftMs != null)
                  _TokenMetricPill(
                    label: l10n.usageMetricTtft,
                    value: formatTurnDuration(usage.lastTurnTtftMs!),
                  ),
                if (onCompact != null)
                  SettingsButton(
                    label: usage.compactionInProgress
                        ? l10n.statusBarCompacting
                        : l10n.statusBarCompactAction,
                    icon: PolyglotIcons.compact,
                    variant: SettingsButtonVariant.quiet,
                    compact: true,
                    loading: usage.compactionInProgress,
                    tooltip: usage.compactionInProgress
                        ? l10n.statusBarCompactTooltipRunning
                        : (isBusy
                              ? l10n.statusBarCompactTooltipBusy
                              : l10n.statusBarCompactTooltipReady),
                    onTap: (!isBusy && !usage.compactionInProgress)
                        ? () => showCompactConfirmPopover(
                            context,
                            onConfirm: onCompact!,
                          )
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
    this.isRemoteMirror = false,
    this.nativeAutoCompactEnvVarFor,
    this.onCompact,
    this.onOpenAllUsage,
  });

  final AgentRegistry? agentRegistry;
  final SessionSnapshot? session;
  final SettingsService? settingsService;
  final bool isRemoteMirror;
  final String? Function(String agentId)? nativeAutoCompactEnvVarFor;
  final void Function({String? instructions})? onCompact;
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
              _ActiveAutoCompactSummaryCard(
                settingsService: settingsService!,
                agentId: activeAgentId,
                providerName: adapter?.profile.name ?? activeAgentId,
                modelId:
                    session?.modelConfigOption?.currentValue ??
                    session?.models?.currentModelId,
                modelLabel: activeModelLabel,
                isRemoteMirror: isRemoteMirror,
                nativeAutoCompactEnvVar: nativeAutoCompactEnvVarFor?.call(
                  activeAgentId,
                ),
                onManageInSettings: onOpenAllUsage,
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
