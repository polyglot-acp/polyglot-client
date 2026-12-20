import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../../agents/composer_attachment.dart';
import '../../../../services/workspace_file_indexer.dart';
import '../../../../session/goal_format.dart';
import '../../../../session/slash_command_catalog.dart';
import '../composer_overlays.dart';
import 'composer_attachment_coordinator.dart';
import 'composer_history_coordinator.dart';
import 'composer_popover_coordinator.dart';

/// Snapshot returned by [consumeComposerDraft] after validating, recording
/// history, clearing editor state, and detaching staged attachments.
typedef ConsumedComposerDraft = ({
  String rawText,
  String wireText,
  List<ComposerAttachment> attachments,
  ComposerWorkflowMode? workflowMode,
});

/// Applies a selected `/` slash-command entry from the inline popover:
/// universal commands dispatch immediately, supported workflow modes promote
/// into a pill, and ordinary commands insert `/<name> `.
///
/// Origin: ADR 0010 (Wave 2c) — extracted from `ComposerBar._applySlashCommand`.
void applyComposerSlashCommand({
  required SlashCommandEntry entry,
  required bool isBusy,
  required TextEditingController controller,
  required FocusNode focusNode,
  required ComposerPopoverCoordinator popovers,
  required bool Function(ComposerWorkflowMode mode) supportsWorkflowMode,
  required void Function(VoidCallback fn) mutateState,
  required VoidCallback onSyncPopoverOverlay,
  required ValueChanged<ComposerWorkflowMode?> onSetWorkflowMode,
  required Future<void> Function() onShowModelMenu,
  required void Function(String actionId, String args)? onUniversalCommand,
}) {
  final universalId = entry.universalActionId;
  if (universalId != null) {
    if (universalId == 'switch' && isBusy) {
      focusNode.requestFocus();
      return;
    }
    popovers.clearDismissedSlashToken();
    controller.clear();
    mutateState(popovers.clearSlashState);
    onSyncPopoverOverlay();
    if (universalId == 'switch') {
      unawaited(onShowModelMenu());
    } else {
      onUniversalCommand?.call(universalId, '');
    }
    focusNode.requestFocus();
    return;
  }

  final wfMode = entry.workflowMode;
  if (wfMode != null && supportsWorkflowMode(wfMode)) {
    popovers.clearDismissedSlashToken();
    mutateState(() {
      onSetWorkflowMode(wfMode);
      popovers.clearSlashState();
      popovers.clearUnsupportedNotice();
    });
    onSyncPopoverOverlay();
    controller.clear();
    focusNode.requestFocus();
    return;
  }

  popovers.clearDismissedSlashToken();
  final commandToken = entry.advertisedCommand != null
      ? entry.advertisedCommand!.name.trim()
      : entry.name;
  final inserted = '/$commandToken ';
  controller.value = TextEditingValue(
    text: inserted,
    selection: TextSelection.collapsed(offset: inserted.length),
  );
  mutateState(popovers.clearSlashState);
  onSyncPopoverOverlay();
  focusNode.requestFocus();
}

void _spliceActiveMentionToken({
  required TextEditingController controller,
  required int startOffset,
}) {
  final text = controller.text;
  final sel = controller.selection;
  final cursor = sel.isValid && sel.baseOffset >= 0
      ? sel.baseOffset.clamp(0, text.length)
      : text.length;
  if (startOffset >= 0 && startOffset <= cursor) {
    final nextText =
        '${text.substring(0, startOffset)}${text.substring(cursor)}';
    controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: startOffset),
    );
  }
}

/// Removes the active `@...` token from [controller] and attaches the selected
/// cross-session reference chip without duplicating an already staged session.
///
/// Origin: ADR 0010 (Wave 2c) — extracted from `ComposerBar._applyMentionSession`.
void applyComposerMentionSession({
  required SessionReferenceOption session,
  required TextEditingController controller,
  required FocusNode focusNode,
  required ComposerPopoverCoordinator popovers,
  required ComposerAttachmentCoordinator attachments,
  required void Function(VoidCallback fn) mutateState,
  required VoidCallback onSyncPopoverOverlay,
}) {
  _spliceActiveMentionToken(
    controller: controller,
    startOffset: popovers.mentionStartOffset,
  );
  attachments.addSessionMentionIfAbsent(
    ComposerAttachment.session(
      id: attachments.nextAttachmentId(),
      sessionId: session.id,
      title: session.title,
      projectName: session.projectName,
      workspacePath: session.workspacePath,
      sourceNodeId: session.remoteNodeId,
      sourceNodeName: session.remoteNodeName,
    ),
  );
  popovers.clearDismissedMentionToken();
  popovers.clearMentionState();
  mutateState(() {});
  onSyncPopoverOverlay();
  focusNode.requestFocus();
}

/// Removes the active `@...` token from [controller] and attaches the selected
/// workspace file or folder without duplicating an already staged path.
///
/// Origin: ADR 0010 (Wave 2c) — extracted from `ComposerBar._applyMentionItem`.
void applyComposerMentionItem({
  required WorkspaceContextItem item,
  required TextEditingController controller,
  required FocusNode focusNode,
  required ComposerPopoverCoordinator popovers,
  required ComposerAttachmentCoordinator attachments,
  required void Function(VoidCallback fn) mutateState,
  required VoidCallback onSyncPopoverOverlay,
}) {
  _spliceActiveMentionToken(
    controller: controller,
    startOffset: popovers.mentionStartOffset,
  );
  final id = attachments.nextAttachmentId();
  attachments.addPathMentionIfAbsent(
    item.isDirectory
        ? ComposerAttachment.folder(
            id: id,
            absolutePath: item.absolutePath,
            relativePath: item.relativePath,
          )
        : ComposerAttachment.file(
            id: id,
            absolutePath: item.absolutePath,
            relativePath: item.relativePath,
            byteSize: item.byteSize,
          ),
  );
  popovers.clearDismissedMentionToken();
  popovers.clearMentionState();
  mutateState(() {});
  onSyncPopoverOverlay();
  focusNode.requestFocus();
}

/// Validates and consumes the current composer draft, handling universal slash
/// commands (`/fork`, `/usage`, `/changes`, `/switch`, `/new`), bare `/plan`
/// toggling, workflow pill promotion, and `/goal` argument guards before
/// returning the submission snapshot.
///
/// Returns `null` when the submission was blocked (e.g. active upload) or
/// handled locally (universal command / workflow promotion / bare `/plan`).
///
/// Origin: ADR 0010 (Wave 2c) — extracted from `ComposerBar._consumeCurrentDraft`.
ConsumedComposerDraft? consumeComposerDraft({
  required bool allowBarePlanToggle,
  required bool isBusy,
  required ComposerWorkflowMode? activeWorkflowMode,
  required TextEditingController controller,
  required FocusNode focusNode,
  required ComposerAttachmentCoordinator attachments,
  required ComposerHistoryCoordinator history,
  required ComposerPopoverCoordinator popovers,
  required bool Function(ComposerWorkflowMode mode) supportsWorkflowMode,
  required void Function(VoidCallback fn) mutateState,
  required ValueChanged<ComposerWorkflowMode?> onSetWorkflowMode,
  required VoidCallback onClearMarkdownPreview,
  required VoidCallback onSyncPopoverOverlay,
  required Future<void> Function() onShowModelMenu,
  required void Function(String actionId, String args)? onUniversalCommand,
  required void Function(String text, List<ComposerAttachment> attachments)
  onSubmitBarePlanToggle,
}) {
  if (attachments.hasBlockingUpload) {
    return null;
  }
  final rawText = controller.text.trim();
  if (rawText.isEmpty && attachments.isEmpty) {
    if (allowBarePlanToggle &&
        !isBusy &&
        activeWorkflowMode == ComposerWorkflowMode.plan) {
      mutateState(() => onSetWorkflowMode(null));
      onSubmitBarePlanToggle('/plan', const []);
    }
    return null;
  }

  if (activeWorkflowMode == null && rawText.startsWith('/')) {
    final parsed = SlashCommandCatalog.parseLeadingSlash(rawText);
    if (parsed != null) {
      final lower = parsed.command.toLowerCase();
      if (lower == 'fork' ||
          lower == 'usage' ||
          lower == 'changes' ||
          lower == 'switch' ||
          lower == 'new') {
        if (lower == 'switch' && isBusy) {
          focusNode.requestFocus();
          return null;
        }
        controller.clear();
        mutateState(() {
          popovers.clearSlashState();
          popovers.clearUnsupportedNotice();
        });
        if (lower == 'switch' && parsed.args.isEmpty) {
          unawaited(onShowModelMenu());
        } else {
          onUniversalCommand?.call(lower, parsed.args);
        }
        focusNode.requestFocus();
        return null;
      }
      if (parsed.args.isEmpty && attachments.isEmpty) {
        final mode = ComposerWorkflowMode.fromCommandName(lower);
        if (mode != null &&
            mode.requiresArgument &&
            supportsWorkflowMode(mode)) {
          mutateState(() {
            onSetWorkflowMode(mode);
            popovers.clearSlashState();
            popovers.clearUnsupportedNotice();
          });
          controller.clear();
          focusNode.requestFocus();
          return null;
        }
        if (GoalPromptFormat.commandRequiresArgument(lower)) {
          final next = '/$lower ';
          controller.value = TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: next.length),
          );
          mutateState(popovers.clearSlashState);
          focusNode.requestFocus();
          return null;
        }
      }
    }
  }

  if (activeWorkflowMode != null &&
      activeWorkflowMode.requiresArgument &&
      rawText.isEmpty) {
    focusNode.requestFocus();
    return null;
  }

  final wireText = activeWorkflowMode != null
      ? (rawText.toLowerCase().startsWith('/${activeWorkflowMode.slashName} ')
            ? rawText
            : (rawText.isEmpty
                  ? '/${activeWorkflowMode.slashName}'
                  : '/${activeWorkflowMode.slashName} $rawText'))
      : rawText;

  final snapshot = attachments.takeForSubmission();
  history.recordPrompt(rawText, workflowModeName: activeWorkflowMode?.slashName);
  history.reset();
  popovers.clearDismissedTokens();
  controller.clear();
  mutateState(() {
    onSetWorkflowMode(null);
    onClearMarkdownPreview();
    popovers.clearUnsupportedNotice();
    popovers.clearSlashState();
    popovers.clearMentionState();
  });
  onSyncPopoverOverlay();
  return (
    rawText: rawText,
    wireText: wireText,
    attachments: snapshot,
    workflowMode: activeWorkflowMode,
  );
}
