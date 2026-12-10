import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/local_api_service.dart';
import '../../design/glow_layer.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';

/// Border-diet Aerospace approval sheet surfaced when an agent or local API
/// client invokes `polyglot_send_to_session` under a policy requiring user
/// confirmation (M4.5 Phase 3).
final class CrossSessionApprovalBar extends StatelessWidget {
  const CrossSessionApprovalBar({
    super.key,
    required this.request,
    required this.onDecide,
    this.additionalPendingCount = 0,
    this.onJumpToSession,
  });

  final PendingCrossSessionDispatch request;
  final ValueChanged<CrossSessionApprovalDecision> onDecide;
  final int additionalPendingCount;
  final ValueChanged<String>? onJumpToSession;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final callerLabel =
        request.callerSessionTitle ?? request.callerSessionId ?? 'Local API';
    final headline = request.willCreateSession
        ? l10n.crossSessionApprovalCreateTitle(request.targetSessionTitle)
        : l10n.crossSessionApprovalTitle(request.targetSessionTitle);
    final previewPrompt = request.prompt.length > 360
        ? '${request.prompt.substring(0, 360)}…'
        : request.prompt;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.borderSubtle),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: context.isDark ? 0.42 : 0.12),
            offset: const Offset(0, 8),
            blurRadius: 24,
            spreadRadius: -4,
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 2,
            color: colors.accentSecondary.withValues(alpha: 0.82),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 13),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    PolyglotGlowLayer(
                      color: colors.accentSecondary,
                      style: PolyglotGlowStyle.rimHalo,
                      radius: 10.5,
                      darkOpacity: 0.19,
                      lightOpacity: 0.08,
                      child: Icon(
                        PolyglotIcons.shield,
                        size: 15,
                        color: colors.accentSecondary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6.5,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: colors.accentSecondary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        l10n.crossSessionApprovalBadge,
                        style: PolyglotTypography.monoBadge(
                          colors.accentSecondary,
                          size: 9.5,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        headline,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 12.5,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (additionalPendingCount > 0) ...[
                      const SizedBox(width: 8),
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
                          l10n.crossSessionApprovalMorePending(
                            additionalPendingCount,
                          ),
                          style: PolyglotTypography.monoBadge(
                            colors.textMuted,
                            size: 9.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    InkWell(
                      onTap:
                          request.callerSessionId != null &&
                              onJumpToSession != null
                          ? () => onJumpToSession!(request.callerSessionId!)
                          : null,
                      borderRadius: BorderRadius.circular(4),
                      child: Text(
                        l10n.crossSessionApprovalFrom(callerLabel),
                        style: PolyglotTypography.uiLabel(
                          request.callerSessionId != null &&
                                  onJumpToSession != null
                              ? colors.accentPrimary
                              : colors.textMuted,
                          size: 11,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ),
                    Text(
                      '·',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11,
                      ),
                    ),
                    Text(
                      l10n.crossSessionApprovalDepth(
                        request.delegationDepth,
                        request.maxDelegationDepth,
                      ),
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 10.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    if (request.targetProjectName != null &&
                        request.targetProjectName!.isNotEmpty) ...[
                      Text(
                        '·',
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 11,
                        ),
                      ),
                      Text(
                        request.targetProjectName!,
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 11,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                Container(
                  constraints: const BoxConstraints(maxHeight: 96),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: colors.bgSubtle,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SingleChildScrollView(
                    child: Text(
                      previewPrompt,
                      style: PolyglotTypography.body(
                        colors.textSecondary,
                        size: 12,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 11),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.end,
                  children: [
                    _buildActionButton(
                      colors,
                      label: l10n.crossSessionApprovalDeny,
                      backgroundColor: colors.bgHover,
                      foregroundColor: colors.textSecondary,
                      onTap: () =>
                          onDecide(CrossSessionApprovalDecision.deny),
                    ),
                    if (request.isSameProject)
                      _buildActionButton(
                        colors,
                        label: l10n.crossSessionApprovalAllowProject,
                        backgroundColor: colors.bgAccentSubtle,
                        foregroundColor: colors.accentPrimary,
                        onTap: () => onDecide(
                          CrossSessionApprovalDecision.allowSameProject,
                        ),
                      )
                    else
                      _buildActionButton(
                        colors,
                        label: l10n.crossSessionApprovalAllowAll,
                        backgroundColor: colors.bgAccentSubtle,
                        foregroundColor: colors.accentPrimary,
                        onTap: () =>
                            onDecide(CrossSessionApprovalDecision.allowAll),
                      ),
                    _buildActionButton(
                      colors,
                      label: l10n.crossSessionApprovalAllowOnce,
                      backgroundColor: colors.accentPrimary,
                      foregroundColor: Colors.white,
                      fontWeight: FontWeight.w600,
                      onTap: () =>
                          onDecide(CrossSessionApprovalDecision.allowOnce),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionButton(
    PolyglotColors colors, {
    required String label,
    required Color backgroundColor,
    required Color foregroundColor,
    required VoidCallback onTap,
    FontWeight fontWeight = FontWeight.w500,
  }) => SizedBox(
    height: 30,
    child: PolyglotChip(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      borderRadius: 7,
      backgroundColor: backgroundColor,
      child: Center(
        widthFactor: 1,
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: PolyglotTypography.uiLabel(
            foregroundColor,
            size: 12,
            weight: fontWeight,
          ),
        ),
      ),
    ),
  );
}
