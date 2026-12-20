import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../../l10n/l10n.dart';
import '../../../../services/app_settings.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../../../design/provider_icon.dart';
import '../controllers/composer_popover_coordinator.dart';
import 'composer_menu_primitives.dart';

/// Primary right-hand composer action cluster handling:
/// - Inline `!` / `!!` shell run button
/// - Busy-state Queue / Steer / Stop cluster
/// - Idle Send / Broadcast / Fork dispatch button
final class ComposerActionButton extends StatelessWidget {
  const ComposerActionButton({
    super.key,
    required this.canSend,
    required this.shellMode,
    required this.isBusy,
    required this.hasDraft,
    required this.busySubmitBehavior,
    required this.supportsNativeSteer,
    required this.isRemoteUplink,
    required this.isForkSend,
    required this.isBroadcastSend,
    required this.broadcastSlotCount,
    required this.onSubmitShell,
    required this.onSubmitIfReady,
    required this.onStop,
    this.onQueueDraft,
    this.onInstantSendDraft,
  });

  final bool canSend;
  final ComposerShellMode? shellMode;
  final bool isBusy;
  final bool hasDraft;
  final BusySubmitBehavior busySubmitBehavior;
  final bool supportsNativeSteer;
  final bool isRemoteUplink;
  final bool isForkSend;
  final bool isBroadcastSend;
  final int broadcastSlotCount;
  final VoidCallback onSubmitShell;
  final VoidCallback onSubmitIfReady;
  final VoidCallback onStop;
  final VoidCallback? onQueueDraft;
  final VoidCallback? onInstantSendDraft;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final mode = shellMode;
    if (mode != null) {
      final accent = mode == ComposerShellMode.localOnly
          ? colors.accentSecondary
          : colors.accentPrimary;
      final onAccent = mode == ComposerShellMode.localOnly
          ? (context.isDark ? colors.bgCanvas : Colors.white)
          : colors.accentOnPrimary;
      final tip = mode == ComposerShellMode.localOnly
          ? l10n.composerRunLocalShellTooltip
          : l10n.composerRunSharedShellTooltip;
      return Tooltip(
        message: tip,
        child: MouseRegion(
          cursor: canSend ? SystemMouseCursors.click : SystemMouseCursors.basic,
          child: GestureDetector(
            key: const ValueKey<String>('composer-shell-run-button'),
            behavior: HitTestBehavior.opaque,
            onTap: canSend ? onSubmitShell : null,
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: canSend ? accent : colors.bgHover,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Center(
                child: Icon(
                  Icons.play_arrow_rounded,
                  size: 18,
                  color: canSend ? onAccent : colors.textMuted,
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (isBusy) {
      final hasQueueOrSteer =
          hasDraft && (onQueueDraft != null || onInstantSendDraft != null);
      if (hasQueueOrSteer) {
        final modEnter = Platform.isMacOS ? '⌘Enter' : 'Ctrl+Enter';
        final steerOnEnter =
            busySubmitBehavior == BusySubmitBehavior.enterSteersCtrlEnterQueues;
        final steerShortcut = steerOnEnter ? 'Enter' : modEnter;
        final queueShortcut = steerOnEnter ? modEnter : 'Enter';
        final steerLabel = supportsNativeSteer
            ? l10n.composerSteerButton
            : l10n.composerSendNowButton;
        final steerTooltip = supportsNativeSteer
            ? l10n.composerSteerTooltip(steerShortcut)
            : l10n.composerInterruptSendTooltip(steerShortcut);
        final queueTooltip = l10n.composerQueueTooltip(queueShortcut);

        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (onQueueDraft != null)
              Tooltip(
                message: queueTooltip,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: const ValueKey<String>('composer-queue-button'),
                    behavior: HitTestBehavior.opaque,
                    onTap: onQueueDraft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: steerOnEnter
                            ? colors.bgHover
                            : colors.accentPrimary,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.queue_play_next_rounded,
                            size: 12.5,
                            color: steerOnEnter
                                ? colors.textPrimary
                                : colors.accentOnPrimary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            l10n.composerQueueButton,
                            style: PolyglotTypography.uiLabel(
                              steerOnEnter
                                  ? colors.textPrimary
                                  : colors.accentOnPrimary,
                              size: 11.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (onQueueDraft != null && onInstantSendDraft != null)
              const SizedBox(width: 5),
            if (onInstantSendDraft != null)
              Tooltip(
                message: steerTooltip,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: const ValueKey<String>('composer-instant-send-button'),
                    behavior: HitTestBehavior.opaque,
                    onTap: onInstantSendDraft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: steerOnEnter
                            ? colors.accentPrimary
                            : colors.bgAccentSubtle,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.keyboard_return_rounded,
                            color: steerOnEnter
                                ? colors.accentOnPrimary
                                : colors.accentPrimary,
                            size: 13,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            steerLabel,
                            style: PolyglotTypography.uiLabel(
                              steerOnEnter
                                  ? colors.accentOnPrimary
                                  : colors.accentPrimary,
                              size: 11.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            const SizedBox(width: 5),
            Tooltip(
              message: l10n.composerStopTurnTooltip,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: const ValueKey<String>('composer-stop-button'),
                  behavior: HitTestBehavior.opaque,
                  onTap: onStop,
                  child: Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: colors.bgHover,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      PolyglotIcons.stop,
                      size: 13,
                      color: colors.statusDanger,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      }

      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          key: const ValueKey<String>('composer-stop-button'),
          onTap: onStop,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: colors.bgHover,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(PolyglotIcons.stop, size: 13, color: colors.statusDanger),
                const SizedBox(width: 5),
                Text(
                  l10n.commonStop,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final radius = BorderRadius.circular(9);
    final sendAccent = isRemoteUplink
        ? composerDeepSpaceAccent(context)
        : colors.accentPrimary;
    final onSendAccent = isRemoteUplink
        ? (context.isDark ? colors.bgCanvas : Colors.white)
        : colors.accentOnPrimary;
    final isBranchDispatchSend = isForkSend || isBroadcastSend;
    final sendButton = MouseRegion(
      cursor: canSend ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        key: const ValueKey<String>('composer-send-button'),
        onTap: canSend ? onSubmitIfReady : null,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.bgHover,
                  borderRadius: radius,
                ),
              ),
            ),
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: canSend ? 1.0 : 0.0,
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: sendAccent,
                    borderRadius: radius,
                  ),
                ),
              ),
            ),
            Padding(
              padding: isBranchDispatchSend
                  ? const EdgeInsets.symmetric(horizontal: 8.5, vertical: 7.5)
                  : const EdgeInsets.all(7.5),
              child: isBranchDispatchSend
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ForkBranchGlyph(
                          size: 13,
                          color: canSend ? onSendAccent : colors.textMuted,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '$broadcastSlotCount',
                          style: PolyglotTypography.monoBadge(
                            canSend ? onSendAccent : colors.textMuted,
                            size: 11,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ],
                    )
                  : Icon(
                      PolyglotIcons.send,
                      size: 15,
                      color: canSend ? onSendAccent : colors.textMuted,
                    ),
            ),
          ],
        ),
      ),
    );
    if (!isBranchDispatchSend) return sendButton;
    return Tooltip(
      message: isForkSend
          ? l10n.composerForkSubmitCount(broadcastSlotCount)
          : l10n.composerBroadcastSendToCount(broadcastSlotCount),
      child: sendButton,
    );
  }
}
