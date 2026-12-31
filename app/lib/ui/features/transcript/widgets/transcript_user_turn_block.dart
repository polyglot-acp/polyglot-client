import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart' show WorkspacePathCatalog;
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart'
    show PolyglotSessionPortalTarget;

import '../../../../agents/agent_registry.dart';
import '../../../../infra/desktop_window.dart';
import '../../../../infra/file_preview_loader.dart';
import '../../../../session/session_controller.dart';
import '../../../../session/transcript_models.dart';
import '../../preview/image_lightbox_dialog.dart';
import '../anchor_side_branches_strip.dart';
import 'transcript_entry_primitives.dart';
import 'user_prompt_card.dart';

/// Resolves a per-prompt device-origin badge label only when multiple devices
/// have participated in [entries] (zero visual clutter on single-device threads).
String? resolveTranscriptPromptDeviceOrigin({
  required List<TranscriptEntry> entries,
  required UserPromptEntry prompt,
  String? hostDeviceName,
}) {
  final hostName = hostDeviceName?.trim() ?? '';
  final distinct = <String>{};
  var hasExplicitForeignSender = false;
  for (final entry in entries) {
    if (entry is! UserPromptEntry) continue;
    final raw = entry.senderDeviceName?.trim() ?? '';
    final effective = raw.isNotEmpty ? raw : hostName;
    if (effective.isNotEmpty) {
      distinct.add(effective);
    }
    if (raw.isNotEmpty && hostName.isNotEmpty && raw != hostName) {
      hasExplicitForeignSender = true;
    }
  }
  if (distinct.length <= 1 && !hasExplicitForeignSender) {
    return null;
  }
  final promptDevice = prompt.senderDeviceName?.trim() ?? '';
  if (promptDevice.isNotEmpty) return promptDevice;
  return hostName.isNotEmpty ? hostName : null;
}

/// Renders a user prompt card paired with any attached ADR 0007 side-branch strip.
final class TranscriptUserTurnBlock extends StatelessWidget {
  const TranscriptUserTurnBlock({
    super.key,
    required this.controller,
    required this.state,
    required this.entries,
    required this.prompt,
    required this.workspacePath,
    this.workspacePathCatalog = WorkspacePathCatalog.empty,
    required this.showImageThumbnails,
    this.showChainOfThought = true,
    required this.onJumpToEntry,
    required this.onForkFromPrompt,
    required this.onResetMainlineHere,
    required this.onEnqueueTurnQuote,
    required this.onOpenDiffInReview,
    this.hostDeviceName,
    this.agentRegistry,
    this.onOpenFileLink,
    this.onOpenImageLightbox,
    this.remoteFileLoader,
    this.onOpenSession,
    this.existingSessionIds,
    this.onOpenTurnGraph,
    this.onOpenSessionPortal,
    this.resolveNodeName,
  });

  final SessionController controller;
  final SessionSnapshot state;
  final List<TranscriptEntry> entries;
  final UserPromptEntry prompt;
  final String workspacePath;
  final WorkspacePathCatalog workspacePathCatalog;
  final bool showImageThumbnails;
  final bool showChainOfThought;
  final String? hostDeviceName;
  final AgentRegistry? agentRegistry;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final void Function(List<LightboxImageItem> items, {int initialIndex})?
  onOpenImageLightbox;
  final RemoteAssetPreviewLoader? remoteFileLoader;
  final ValueChanged<String> onJumpToEntry;
  final ValueChanged<String>? onOpenSession;
  final Set<String>? existingSessionIds;
  final VoidCallback onForkFromPrompt;
  final VoidCallback onResetMainlineHere;
  final void Function(String? targetSessionId, String? targetBranchId)?
  onOpenTurnGraph;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;
  final String? Function(String nodeId)? resolveNodeName;
  final void Function({
    required AssistantMessageEntry message,
    required String quotedText,
    required int turnIndex,
  })
  onEnqueueTurnQuote;
  final ValueChanged<String> onOpenDiffInReview;

  @override
  Widget build(BuildContext context) {
    final promptIdx = entries.indexWhere((e) => e.id == prompt.id);
    // Hide Reset button completely on Turn 1 (first active UserPromptEntry #16).
    final canResetFromPrompt =
        promptIdx > 0 &&
        entries.take(promptIdx).any((e) => e is UserPromptEntry);
    var turnIndex = 0;
    for (
      var i = 0;
      i <= (promptIdx >= 0 ? promptIdx : entries.length - 1);
      i++
    ) {
      if (entries[i] is UserPromptEntry) turnIndex++;
    }

    final isHostPrompt = prompt.turnMeta?.isHost == true;
    final card = UserPromptCard(
      entry: prompt,
      workspacePath: workspacePath,
      currentSessionId: state.id,
      deviceOriginLabel: resolveTranscriptPromptDeviceOrigin(
        entries: entries,
        prompt: prompt,
        hostDeviceName: hostDeviceName,
      ),
      showImageThumbnails: showImageThumbnails,
      onOpenFileLink: onOpenFileLink,
      onOpenImageLightbox: onOpenImageLightbox,
      remoteFileLoader: remoteFileLoader,
      onJumpToEntry: onJumpToEntry,
      onOpenSession: onOpenSession,
      existingSessionIds: existingSessionIds,
      onForkFromPrompt: isHostPrompt ? null : onForkFromPrompt,
      onResetMainlineHere: (!isHostPrompt && canResetFromPrompt)
          ? onResetMainlineHere
          : null,
      isTextIncomplete:
          state.remoteCatalog?.entryMeta(prompt.id)?.isTextIncomplete ?? false,
    );
    final attachedBranches = state.sideBranches
        .where(
          (b) =>
              b.anchorEntryId == prompt.id &&
              b.status != SideBranchStatus.detached,
        )
        .toList(growable: false);
    if (attachedBranches.isEmpty) return card;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        card,
        AnchorSideBranchesStrip(
          anchorEntryId: prompt.id,
          branches: attachedBranches,
          allEntries: state.entries,
          workspacePath: workspacePath,
          workspacePathCatalog: workspacePathCatalog,
          agentRegistry: agentRegistry,
          showChainOfThought: showChainOfThought,
          onAdopt: (branchId, {required switchAdopted}) async {
            await controller.landBranch(
              branchId: branchId,
              switchAdopted: switchAdopted,
            );
          },
          onLandSelected: (branchIds) async {
            await controller.landBranches(
              branchIds: branchIds,
              switchAdopted: false,
            );
          },
          onPrune: (branchId) =>
              unawaited(controller.pruneBranch(branchId: branchId)),
          onRestore: (branchId) =>
              unawaited(controller.restoreBranch(branchId: branchId)),
          onCancel: (branchId) =>
              unawaited(controller.cancelBranch(branchId: branchId)),
          onPeerPeek: (branchId) => controller.peekBranch(branchId: branchId),
          onSendFollowup: (branchId, text) => unawaited(
            controller.sendBranchPrompt(branchId: branchId, prompt: text),
          ),
          onOpenInTurnGraph: onOpenTurnGraph,
          onOpenSessionPortal: onOpenSessionPortal,
          onQuoteBranchEntry: (msg, text) => onEnqueueTurnQuote(
            message: msg,
            quotedText: text,
            turnIndex: turnIndex,
          ),
          onOpenFileLink: onOpenFileLink,
          onOpenImage: (urlOrPath) => openTranscriptImageTarget(
            urlOrPath,
            workspacePath: workspacePath,
            onOpenFileLink: onOpenFileLink,
            onOpenImageLightbox: onOpenImageLightbox,
          ),
          onOpenDiffInReview: onOpenDiffInReview,
          remoteFileLoader: remoteFileLoader,
          resolveNodeName: resolveNodeName,
        ),
      ],
    );
  }
}
