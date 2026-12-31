import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/command_registry.dart';
import '../../../session/remote_catalog_state.dart';
import '../../../session/transcript_models.dart';
import '../../design/file_icon_theme.dart';
import '../../design/glow_layer.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../review/diff_view.dart';
import '../transcript/widgets/remote_catalog_detail_widgets.dart';

/// Border-diet floating permission approval sheet rendered directly above the
/// composer whenever the agent awaits user confirmation (`session/request_permission`).
///
/// Shortcuts:
/// - `Enter` (`↵`) → primary allow (`allow_once`)
/// - `⌘↵` / `Ctrl+Enter` → persistent/scoped allow (`allow_always` / workspace)
/// - `Esc` → deny / reject
final class ApprovalBar extends StatelessWidget {
  const ApprovalBar({
    super.key,
    required this.pending,
    required this.workspacePath,
    required this.onSelectOption,
    required this.onCancel,
    this.onViewFullDiff,
    this.remoteApprovalDetail,
    this.onLoadMoreDetail,
  });

  final PendingPermission pending;
  final String workspacePath;
  final ValueChanged<String> onSelectOption;
  final VoidCallback onCancel;
  final ValueChanged<String>? onViewFullDiff;
  final RemoteApprovalDetailState? remoteApprovalDetail;
  final VoidCallback? onLoadMoreDetail;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final request = pending.request;
    final diff = request.primaryDiff;
    final command = request.commandPreview;
    final primaryAllow = request.primaryAllowOption;
    final alwaysAllow = request.primaryAllowAlwaysOption;
    final primaryReject = request.primaryRejectOption;
    final allowOnceHint = DefaultShortcuts.approvePermission.platformLabel;
    final allowAlwaysHint =
        DefaultShortcuts.approvePermissionAlways.platformLabel;

    final kindLabel = switch ((request.kind ?? request.toolName ?? 'action')
        .toLowerCase()) {
      'execute' => 'RUN',
      'edit' => 'EDIT',
      final other => other.toUpperCase(),
    };
    final targetPath = diff != null
        ? diff.path
        : (request.locations.isNotEmpty ? request.locations.first.path : null);
    final targetDisplay = targetPath != null
        ? displayRelativePath(targetPath, workspacePath)
        : (request.title ?? 'Agent action');

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: context.isDark ? 0.38 : 0.10),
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
          // Quiet 2px Kapton top signal edge (no full-box border fatigue).
          Container(
            height: 2,
            color: colors.accentSecondary.withValues(alpha: 0.78),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 13),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LayoutBuilder(
                  builder: (context, constraints) {
                    final compact = constraints.maxWidth < 380;
                    final shieldIcon = PolyglotGlowLayer(
                      color: colors.accentSecondary,
                      style: PolyglotGlowStyle.rimHalo,
                      radius: 10.5,
                      darkOpacity: 0.19,
                      lightOpacity: 0.12,
                      child: Icon(
                        PolyglotIcons.shield,
                        size: 15,
                        color: colors.accentSecondary,
                      ),
                    );
                    final kindBadge = ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 84),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: kindLabel == 'EDIT'
                              ? colors.accentSecondary.withValues(
                                  alpha: context.isDark ? 0.14 : 0.13,
                                )
                              : colors.bgSubtle,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          kindLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.monoBadge(
                            kindLabel == 'EDIT'
                                ? colors.accentSecondary
                                : colors.textMuted,
                            size: 9.5,
                          ),
                        ),
                      ),
                    );
                    final fullDiffLink =
                        (diff != null && onViewFullDiff != null)
                        ? MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => onViewFullDiff!(
                                request.toolCallId ?? 'pending-permission',
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    context.l10n.approvalFullDiff,
                                    maxLines: 1,
                                    softWrap: false,
                                    style: PolyglotTypography.uiLabel(
                                      colors.accentPrimary,
                                      size: 11.5,
                                    ),
                                  ),
                                  const SizedBox(width: 3),
                                  Icon(
                                    PolyglotIcons.openInNew,
                                    size: 11.5,
                                    color: colors.accentPrimary,
                                  ),
                                ],
                              ),
                            ),
                          )
                        : null;

                    if (compact) {
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Row(
                                  children: [
                                    shieldIcon,
                                    const SizedBox(width: 7),
                                    Flexible(
                                      child: Text(
                                        context.l10n.approvalNeededTitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: PolyglotTypography.uiLabel(
                                          colors.textPrimary,
                                          size: 12.5,
                                          weight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    kindBadge,
                                  ],
                                ),
                              ),
                              if (fullDiffLink != null) ...[
                                const SizedBox(width: 8),
                                fullDiffLink,
                              ],
                            ],
                          ),
                          const SizedBox(height: 5),
                          Row(
                            children: [
                              if (targetPath != null) ...[
                                PolyglotFileIcon(
                                  filePath: targetPath,
                                  size: 13.5,
                                ),
                                const SizedBox(width: 6),
                              ],
                              Expanded(
                                child: Text(
                                  targetDisplay,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: PolyglotTypography.monoBadge(
                                    colors.textSecondary,
                                    size: 11.5,
                                    weight: FontWeight.w400,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      );
                    }

                    return Row(
                      children: [
                        shieldIcon,
                        const SizedBox(width: 8),
                        Text(
                          context.l10n.approvalNeededTitle,
                          maxLines: 1,
                          softWrap: false,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 8),
                        kindBadge,
                        const SizedBox(width: 8),
                        if (targetPath != null) ...[
                          PolyglotFileIcon(filePath: targetPath, size: 13.5),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: Text(
                            targetDisplay,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.monoBadge(
                              colors.textSecondary,
                              size: 11.5,
                              weight: FontWeight.w400,
                            ),
                          ),
                        ),
                        if (fullDiffLink != null) ...[
                          const SizedBox(width: 10),
                          fullDiffLink,
                        ],
                      ],
                    );
                  },
                ),
                if (diff != null) ...[
                  const SizedBox(height: 10),
                  PolyglotDiffView(
                    displayPath: displayRelativePath(diff.path, workspacePath),
                    oldText: diff.oldText,
                    newText: diff.newText,
                    maxLines: 8,
                    showHeader: false,
                    borderless: true,
                    onViewFullDiff: onViewFullDiff != null
                        ? () => onViewFullDiff!(
                            request.toolCallId ?? 'pending-permission',
                          )
                        : null,
                  ),
                ] else if (command != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: colors.bgCanvas,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1.5),
                          child: Icon(
                            PolyglotIcons.terminal,
                            size: 13.5,
                            color: colors.accentPrimary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SelectableText(
                            '\$ $command',
                            minLines: 1,
                            maxLines: 3,
                            style: PolyglotTypography.mono(
                              colors.textPrimary,
                              size: 12,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (remoteApprovalDetail != null &&
                    (remoteApprovalDetail!.isPartialContent ||
                        remoteApprovalDetail!.isLoadingMore ||
                        remoteApprovalDetail!.loadMoreError != null)) ...[
                  const SizedBox(height: 9),
                  RemoteApprovalPaginationFooter(
                    detail: remoteApprovalDetail!,
                    onLoadMore: onLoadMoreDetail,
                  ),
                ],
                const SizedBox(height: 11),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final opt in request.options)
                      _buildOptionButton(
                        context,
                        colors,
                        option: opt,
                        isPrimaryAllow: opt.optionId == primaryAllow?.optionId,
                        isAlwaysAllow: opt.optionId == alwaysAllow?.optionId,
                        isPrimaryReject:
                            opt.optionId == primaryReject?.optionId,
                        allowOnceHint: allowOnceHint,
                        allowAlwaysHint: allowAlwaysHint,
                      ),
                    if (request.options.isEmpty)
                      SizedBox(
                        height: 30,
                        child: PolyglotChip(
                          onTap: onCancel,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          borderRadius: 7,
                          backgroundColor: colors.bgHover,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  context.l10n.approvalCancelEsc,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: PolyglotTypography.uiLabel(
                                    colors.textSecondary,
                                    size: 12,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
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

  Widget _buildOptionButton(
    BuildContext context,
    PolyglotColors colors, {
    required PermissionOption option,
    required bool isPrimaryAllow,
    required bool isAlwaysAllow,
    required bool isPrimaryReject,
    required String allowOnceHint,
    required String allowAlwaysHint,
  }) {
    final bg = isPrimaryAllow
        ? colors.accentPrimary
        : (option.isReject
              ? colors.statusDanger.withValues(
                  alpha: context.isDark ? 0.12 : 0.09,
                )
              : colors.bgHover);
    final fg = isPrimaryAllow
        ? colors.accentOnPrimary
        : (option.isReject ? colors.statusDanger : colors.textPrimary);
    final hint = isPrimaryAllow
        ? allowOnceHint
        : (isAlwaysAllow
              ? allowAlwaysHint
              : (isPrimaryReject ? 'Esc' : null));

    return SizedBox(
      height: 30,
      child: PolyglotChip(
        onTap: () => onSelectOption(option.optionId),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        borderRadius: 7,
        backgroundColor: bg,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                option.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  fg,
                  size: 12,
                  weight: isPrimaryAllow ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
            if (hint != null) ...[
              const SizedBox(width: 7),
              Text(
                hint,
                maxLines: 1,
                softWrap: false,
                style: PolyglotTypography.monoBadge(
                  isPrimaryAllow
                      ? colors.accentOnPrimary.withValues(alpha: 0.85)
                      : colors.textMuted,
                  size: 10.5,
                  weight: FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
