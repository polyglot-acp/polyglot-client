import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../../agents/agent_profile.dart';
import '../../../../agents/composer_attachment.dart';
import '../../../../services/workspace_file_indexer.dart';
import '../../../../session/slash_command_catalog.dart';
import '../../preview/image_lightbox_dialog.dart';
import '../composer_overlays.dart';
import '../controllers/composer_popover_coordinator.dart';

/// Opens the image lightbox dialog for a staged image attachment.
void openComposerAttachmentPreview({
  required BuildContext context,
  required ComposerAttachment attachment,
  required List<ComposerAttachment> allAttachments,
  required String? workspacePath,
}) {
  if (attachment.kind != ComposerAttachmentKind.image) return;
  final images = allAttachments
      .where((a) => a.kind == ComposerAttachmentKind.image)
      .toList(growable: false);
  final initial = images.indexWhere((a) => a.id == attachment.id);
  unawaited(
    ImageLightboxDialog.show(
      context,
      items: [
        for (final img in images)
          LightboxImageItem(
            displayName: img.displayName,
            path: img.localSourcePath ?? img.path,
            bytes: img.bytes,
          ),
      ],
      initialIndex: initial < 0 ? 0 : initial,
      workspacePath: workspacePath,
    ),
  );
}

/// Builds the floating popover overlay (`/` slash commands, `@` workspace/session
/// mentions, or `!`/`!!` shell Tab completions) anchored to the composer box.
///
/// Origin: ADR 0010 (Wave 2c) — extracted from `ComposerBar._buildPopoverOverlay`
/// so overlay geometry, flip-above/below thresholds, and width clamping live in
/// a focused UI helper.
Widget buildComposerPopoverOverlay({
  required BuildContext overlayContext,
  required GlobalKey composerBoxKey,
  required LayerLink composerLayerLink,
  required bool heroMode,
  required AgentProviderKind providerKind,
  required String agentName,
  required ComposerPopoverCoordinator popovers,
  required TextEditingController controller,
  required FocusNode focusNode,
  required Size? lastOverlayScreenSize,
  required ValueChanged<Size> onOverlayScreenSizeChanged,
  required VoidCallback onScheduleOverlayReposition,
  required ValueChanged<SlashCommandEntry> onApplySlashCommand,
  required ValueChanged<SessionReferenceOption> onApplyMentionSession,
  required ValueChanged<WorkspaceContextItem> onApplyMentionItem,
}) {
  if (!popovers.hasAnyPopover) return const SizedBox.shrink();

  final mqSize = MediaQuery.sizeOf(overlayContext);
  final overlayBox =
      Overlay.maybeOf(overlayContext)?.context.findRenderObject() as RenderBox?;
  final screenSize = (overlayBox != null && overlayBox.hasSize)
      ? overlayBox.size
      : mqSize;

  if (lastOverlayScreenSize != screenSize) {
    onOverlayScreenSizeChanged(screenSize);
    onScheduleOverlayReposition();
  }

  final composerRenderBox =
      composerBoxKey.currentContext?.findRenderObject() as RenderBox?;
  if (composerRenderBox == null ||
      !composerRenderBox.hasSize ||
      !composerRenderBox.attached) {
    onScheduleOverlayReposition();
    return const SizedBox.shrink();
  }

  final targetTopLeft = composerRenderBox.localToGlobal(
    Offset.zero,
    ancestor: overlayBox,
  );
  final targetSize = composerRenderBox.size;

  const topMargin = 48.0;
  const bottomMargin = 12.0;
  const gap = 8.0;
  final spaceAbove = targetTopLeft.dy - topMargin - gap;
  final spaceBelow =
      screenSize.height -
      (targetTopLeft.dy + targetSize.height) -
      bottomMargin -
      gap;
  final openBelow =
      (heroMode && spaceAbove < 180.0 && spaceBelow > spaceAbove) ||
      (spaceAbove < 140.0 && spaceBelow > spaceAbove);
  final availableHeight = openBelow ? spaceBelow : spaceAbove;
  final maxAllowedHeight = popovers.hasSlashPopover ? 380.0 : 248.0;
  final maxHeight = availableHeight.clamp(140.0, maxAllowedHeight);

  final rightSpace = (screenSize.width - targetTopLeft.dx - 12.0).clamp(
    180.0,
    screenSize.width,
  );
  final maxAllowedWidth = popovers.hasSlashPopover ? 560.0 : 540.0;
  final popoverWidth = math
      .min(targetSize.width, math.min(rightSpace, maxAllowedWidth))
      .clamp(180.0, maxAllowedWidth);

  final Widget popoverChild = popovers.hasSlashPopover
      ? SlashCommandPopover(
          catalog: popovers.slashCatalog,
          selectedIndex: popovers.slashSelectedIndex,
          providerKind: providerKind,
          providerName: agentName,
          onSelect: onApplySlashCommand,
          maxHeight: maxHeight,
          margin: EdgeInsets.zero,
          shadowBelow: openBelow,
        )
      : popovers.hasShellCompletionPopover
      ? ShellCompletionPopover(
          items: popovers.shellCompletion!.items,
          selectedIndex: popovers.shellCompletionSelectedIndex,
          prefix: popovers.shellCompletion!.prefix,
          onSelect: (item) => popovers.applyShellCompletionItem(
            controller: controller,
            item: item,
            onRequestFocus: focusNode.requestFocus,
          ),
          maxHeight: maxHeight,
          margin: EdgeInsets.zero,
          shadowBelow: openBelow,
        )
      : WorkspaceMentionPopover(
          query: popovers.activeMentionQuery!,
          sessions: popovers.mentionSessionMatches,
          items: popovers.mentionMatches,
          selectedIndex: popovers.mentionSelectedIndex,
          isLoading: popovers.mentionScanning,
          onSelectSession: onApplyMentionSession,
          onSelect: onApplyMentionItem,
          maxHeight: maxHeight,
          margin: EdgeInsets.zero,
          shadowBelow: openBelow,
        );

  return Align(
    alignment: Alignment.topLeft,
    child: CompositedTransformFollower(
      link: composerLayerLink,
      showWhenUnlinked: false,
      targetAnchor: openBelow ? Alignment.bottomLeft : Alignment.topLeft,
      followerAnchor: openBelow ? Alignment.topLeft : Alignment.bottomLeft,
      offset: Offset(0, openBelow ? gap : -gap),
      child: Material(
        color: Colors.transparent,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: popoverWidth,
            maxHeight: maxHeight,
          ),
          child: popoverChild,
        ),
      ),
    ),
  );
}
