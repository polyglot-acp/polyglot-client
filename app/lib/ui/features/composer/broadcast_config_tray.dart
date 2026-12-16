import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../session/transcript_models.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../../design/provider_icon.dart';
import '../settings/settings_primitives.dart';

/// Target candidate rendered as an interactive provider toggle inside
/// [BroadcastConfigTray].
final class BroadcastTargetOption {
  const BroadcastTargetOption({
    required this.id,
    required this.name,
  });

  final String id;
  final String name;
}

/// Docked Aerospace broadcast configuration tray matching [PromptQueueTray]
/// (`bgSubtle`, `radius: 10`, hairline accent border, `monoBadge` header,
/// `ProviderIcon` target chips, 3-way [BranchReturnPolicy] segmented control,
/// and per-send `1-round` / `Stay on` toggle).
final class BroadcastConfigTray extends StatelessWidget {
  const BroadcastConfigTray({
    super.key,
    required this.candidates,
    required this.selectedIds,
    required this.returnPolicy,
    required this.singleRound,
    required this.onToggleTarget,
    required this.onReturnPolicyChanged,
    required this.onToggleSingleRound,
    required this.onClose,
  });

  final List<BroadcastTargetOption> candidates;
  final Set<String> selectedIds;
  final BranchReturnPolicy returnPolicy;
  final bool singleRound;
  final ValueChanged<String> onToggleTarget;
  final ValueChanged<BranchReturnPolicy> onReturnPolicyChanged;
  final VoidCallback onToggleSingleRound;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;

    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Container(
        key: const ValueKey<String>('composer-broadcast-strip'),
        decoration: BoxDecoration(
          color: colors.bgSubtle,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: colors.accentPrimary.withValues(alpha: 0.36),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Row 1: Header + target toggles + close
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 7, 6, 7),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ForkBranchGlyph(
                          color: colors.accentPrimary,
                          size: 12.5,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          l10n.composerBroadcastTitle,
                          style: PolyglotTypography.monoBadge(
                            colors.accentPrimary,
                            size: 10,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final c in candidates)
                          SettingsFilterChip(
                            key: ValueKey<String>(
                              'composer-broadcast-agent-${c.id}',
                            ),
                            label: c.name,
                            selected: selectedIds.contains(c.id),
                            leading: ProviderIcon.forAgentId(
                              c.id,
                              size: 12,
                              branded: true,
                            ),
                            onTap: () => onToggleTarget(c.id),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  PolyglotIconButton(
                    key: const ValueKey<String>('composer-broadcast-close'),
                    icon: PolyglotIcons.close,
                    size: 13.5,
                    padding: const EdgeInsets.all(4),
                    tooltip: l10n.composerBroadcastExitTooltip,
                    onPressed: onClose,
                  ),
                ],
              ),
            ),
            Divider(
              height: 1,
              thickness: 1,
              color: colors.borderSubtle.withValues(alpha: 0.42),
            ),
            // Row 2: 3-way return policy + 1-round auto-exit pill
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 7),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  SettingsSegmentedControl<BranchReturnPolicy>(
                    key: const ValueKey<String>(
                      'composer-broadcast-return-policy',
                    ),
                    value: returnPolicy,
                    onElevatedSurface: false,
                    items: [
                      (BranchReturnPolicy.direct, l10n.branchPolicyDirect),
                      (BranchReturnPolicy.manual, l10n.branchPolicyManual),
                      (
                        BranchReturnPolicy.agentDecided,
                        l10n.branchPolicyAgentDecided,
                      ),
                    ],
                    onChanged: onReturnPolicyChanged,
                  ),
                  SettingsFilterChip(
                    key: const ValueKey<String>('composer-broadcast-one-round'),
                    label: singleRound
                        ? l10n.composerBroadcastOneRound
                        : l10n.composerBroadcastSticky,
                    selected: singleRound,
                    tooltip: singleRound
                        ? l10n.composerBroadcastOneRoundTooltip
                        : l10n.composerBroadcastStickyTooltip,
                    leading: Icon(
                      singleRound
                          ? Icons.looks_one_outlined
                          : Icons.all_inclusive_rounded,
                      size: 12.5,
                      color: singleRound
                          ? colors.accentPrimary
                          : colors.textMuted,
                    ),
                    onTap: onToggleSingleRound,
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
