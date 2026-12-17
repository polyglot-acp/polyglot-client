import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../settings/settings_primitives.dart';

/// First-time Desktop Aerospace consent dialog explaining parallel side-branch
/// execution permissions (auto-approved read-only host blocking + isolated Git
/// Worktree rules for writable branches, ADR 0007 v2 `#6`).
final class BranchBypassConsentDialog extends StatefulWidget {
  const BranchBypassConsentDialog({super.key});

  /// Shows the consent dialog and returns `({confirmed, dontShowAgain})`, or
  /// `null` if dismissed via backdrop / Escape.
  static Future<({bool confirmed, bool dontShowAgain})?> show(
    BuildContext context,
  ) => showDialog<({bool confirmed, bool dontShowAgain})>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.45),
    builder: (_) => const BranchBypassConsentDialog(),
  );

  /// Gates a parallel broadcast or side-branch fork on Desktop when consent has
  /// not yet been permanently dismissed.
  static Future<bool> confirmIfNeeded(
    BuildContext context, {
    required bool isDismissed,
    VoidCallback? onDismissPermanently,
  }) async {
    if (isDismissed) return true;
    final result = await show(context);
    if (result == null || !result.confirmed) return false;
    if (result.dontShowAgain) {
      onDismissPermanently?.call();
    }
    return true;
  }

  @override
  State<BranchBypassConsentDialog> createState() =>
      _BranchBypassConsentDialogState();
}

final class _BranchBypassConsentDialogState
    extends State<BranchBypassConsentDialog> {
  bool _dontShowAgain = false;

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
          key: const ValueKey<String>('branch-bypass-consent-dialog'),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: colors.accentSecondary.withValues(
                alpha: isDark ? 0.45 : 0.38,
              ),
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
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: colors.accentSecondary.withValues(
                        alpha: isDark ? 0.16 : 0.12,
                      ),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Center(
                      child: Icon(
                        Icons.shield_outlined,
                        size: 15.5,
                        color: colors.accentSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      l10n.branchBypassConsentTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 13.5,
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
              const SizedBox(height: 12),
              Text(
                l10n.branchBypassConsentBody,
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 12,
                  weight: FontWeight.w400,
                ).copyWith(height: 1.5),
              ),
              const SizedBox(height: 14),
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: const ValueKey<String>(
                    'branch-bypass-consent-checkbox',
                  ),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _dontShowAgain = !_dontShowAgain),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AnimatedContainer(
                          duration: PolyglotMotion.fast(context),
                          width: 15,
                          height: 15,
                          decoration: BoxDecoration(
                            color: _dontShowAgain
                                ? colors.accentPrimary
                                : colors.bgSubtle,
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: _dontShowAgain
                                  ? colors.accentPrimary
                                  : colors.borderStrong,
                              width: 1.25,
                            ),
                          ),
                          child: _dontShowAgain
                              ? Icon(
                                  PolyglotIcons.check,
                                  size: 10.5,
                                  color: colors.accentOnPrimary,
                                )
                              : null,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          l10n.branchBypassConsentDontShowAgain,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  SettingsButton(
                    key: const ValueKey<String>(
                      'branch-bypass-consent-cancel',
                    ),
                    label: l10n.branchBypassConsentCancel,
                    variant: SettingsButtonVariant.quiet,
                    onTap: () => Navigator.of(context).pop(
                      const (confirmed: false, dontShowAgain: false),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SettingsButton(
                    key: const ValueKey<String>(
                      'branch-bypass-consent-confirm',
                    ),
                    label: l10n.branchBypassConsentConfirm,
                    icon: Icons.call_split_rounded,
                    variant: SettingsButtonVariant.primary,
                    onTap: () => Navigator.of(context).pop((
                      confirmed: true,
                      dontShowAgain: _dontShowAgain,
                    )),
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
  const ResetMainlineConfirmDialog({
    super.key,
    this.isUserPromptRewind = false,
  });

  final bool isUserPromptRewind;

  static Future<bool> show(
    BuildContext context, {
    bool isUserPromptRewind = false,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.45),
      builder: (_) => ResetMainlineConfirmDialog(
        isUserPromptRewind: isUserPromptRewind,
      ),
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
                isUserPromptRewind
                    ? l10n.turnGraphResetUserConfirmBody
                    : l10n.turnGraphResetConfirmBody,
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
