import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_profile.dart';
import '../../../l10n/l10n.dart';
import '../../../session/transcript_models.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/provider_icon.dart';
import '../settings/settings_primitives.dart';

/// User selection returned by [BranchForkDialog.show].
final class BranchForkRequest {
  const BranchForkRequest({
    required this.agentProfileId,
    required this.returnPolicy,
    this.prompt,
  });

  final String agentProfileId;
  final BranchReturnPolicy returnPolicy;
  final String? prompt;
}

/// Calm Aerospace tonal dialog for forking a side branch from any mainline turn
/// with explicit target agent, return policy, and optional initial prompt.
final class BranchForkDialog extends StatefulWidget {
  const BranchForkDialog({
    super.key,
    required this.profiles,
    required this.initialAgentId,
    required this.initialReturnPolicy,
  });

  final List<AgentProfile> profiles;
  final String initialAgentId;
  final BranchReturnPolicy initialReturnPolicy;

  static Future<BranchForkRequest?> show(
    BuildContext context, {
    required List<AgentProfile> profiles,
    required String initialAgentId,
    BranchReturnPolicy initialReturnPolicy = BranchReturnPolicy.manual,
  }) => showDialog<BranchForkRequest>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.45),
    builder: (_) => BranchForkDialog(
      profiles: profiles,
      initialAgentId: initialAgentId,
      initialReturnPolicy: initialReturnPolicy,
    ),
  );

  @override
  State<BranchForkDialog> createState() => _BranchForkDialogState();
}

final class _BranchForkDialogState extends State<BranchForkDialog> {
  late String _selectedAgentId;
  late BranchReturnPolicy _returnPolicy;
  final TextEditingController _promptController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _selectedAgentId = widget.profiles.any((p) => p.id == widget.initialAgentId)
        ? widget.initialAgentId
        : widget.profiles.first.id;
    _returnPolicy = widget.initialReturnPolicy;
  }

  @override
  void dispose() {
    _promptController.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _promptController.text.trim();
    Navigator.of(context).pop(
      BranchForkRequest(
        agentProfileId: _selectedAgentId,
        returnPolicy: _returnPolicy,
        prompt: trimmed.isEmpty ? null : trimmed,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.72),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.52 : 0.16),
                blurRadius: 32,
                offset: const Offset(0, 12),
                spreadRadius: -4,
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  ForkBranchGlyph(color: colors.accentPrimary, size: 15),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.turnGraphActionFork,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 14,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  SettingsIconButton(
                    icon: PolyglotIcons.close,
                    compact: true,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                l10n.turnGraphForkTargetLabel,
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 11.5,
                  weight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 7),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final p in widget.profiles)
                    SettingsFilterChip(
                      key: ValueKey<String>('fork-dialog-agent-${p.id}'),
                      label: p.name,
                      selected: _selectedAgentId == p.id,
                      leading: ProviderIcon.forAgentId(
                        p.id,
                        size: 12,
                        branded: true,
                      ),
                      onTap: () => setState(() => _selectedAgentId = p.id),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                l10n.branchToolReturnPolicyLabel,
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 11.5,
                  weight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 7),
              SettingsSegmentedControl<BranchReturnPolicy>(
                value: _returnPolicy,
                expand: true,
                items: [
                  (BranchReturnPolicy.direct, l10n.branchPolicyDirect),
                  (BranchReturnPolicy.manual, l10n.branchPolicyManual),
                  (
                    BranchReturnPolicy.agentDecided,
                    l10n.branchPolicyAgentDecided,
                  ),
                ],
                onChanged: (next) => setState(() => _returnPolicy = next),
              ),
              const SizedBox(height: 14),
              SettingsTextField(
                key: const ValueKey<String>('fork-dialog-prompt'),
                controller: _promptController,
                hintText: l10n.turnGraphForkPromptHint,
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  SettingsButton(
                    label: l10n.turnGraphEditCancel,
                    variant: SettingsButtonVariant.quiet,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 8),
                  SettingsButton(
                    key: const ValueKey<String>('fork-dialog-submit'),
                    label: l10n.turnGraphForkSubmit,
                    icon: Icons.call_split_rounded,
                    variant: SettingsButtonVariant.primary,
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

/// Aerospace confirmation dialog protecting destructive mainline resets
/// (soft tombstone with instant Undo support).
final class ResetMainlineConfirmDialog extends StatelessWidget {
  const ResetMainlineConfirmDialog({super.key});

  static Future<bool> show(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.45),
      builder: (_) => const ResetMainlineConfirmDialog(),
    );
    return confirmed ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: colors.statusDanger.withValues(alpha: 0.35),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.52 : 0.16),
                blurRadius: 32,
                offset: const Offset(0, 12),
                spreadRadius: -4,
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
                    Icons.history_rounded,
                    size: 16,
                    color: colors.statusDanger,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.turnGraphResetConfirmTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 13.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                l10n.turnGraphResetConfirmBody,
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 12,
                  weight: FontWeight.w400,
                ).copyWith(height: 1.45),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  SettingsButton(
                    key: const ValueKey<String>('reset-confirm-cancel'),
                    label: l10n.turnGraphEditCancel,
                    variant: SettingsButtonVariant.quiet,
                    onTap: () => Navigator.of(context).pop(false),
                  ),
                  const SizedBox(width: 8),
                  SettingsButton(
                    key: const ValueKey<String>('reset-confirm-proceed'),
                    label: l10n.turnGraphResetConfirmAction,
                    icon: Icons.history_rounded,
                    variant: SettingsButtonVariant.danger,
                    onTap: () => Navigator.of(context).pop(true),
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
