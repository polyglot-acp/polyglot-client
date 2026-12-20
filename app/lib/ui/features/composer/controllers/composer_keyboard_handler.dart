import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../infra/clipboard_image.dart';
import '../../../../services/app_settings.dart';
import '../../../../services/shell_assistant_service.dart';
import '../../../../services/workspace_file_indexer.dart';
import '../../../../session/slash_command_catalog.dart';
import '../composer_overlays.dart';
import '../markdown_text_controller.dart';
import 'composer_attachment_coordinator.dart';
import 'composer_history_coordinator.dart';
import 'composer_popover_coordinator.dart';

/// Handles keyboard shortcuts, CJK IME composition safety, popover selection
/// navigation, input history recall, inline shell controls, Markdown shortcuts,
/// and Enter / Ctrl+Enter submit/queue/steer semantics for the composer editor.
///
/// Origin: ADR 0010 (Wave 2c) — extracted from `ComposerBar._handleKeyEvent`
/// so key-event priority ordering is explicit and isolated from widget layout.
KeyEventResult handleComposerEditorKeyEvent({
  required KeyEvent event,
  required TextEditingController controller,
  required FocusNode focusNode,
  required ComposerPopoverCoordinator popovers,
  required ComposerAttachmentCoordinator attachments,
  required ComposerHistoryCoordinator history,
  required ComposerWorkflowMode? activeWorkflowMode,
  required bool heroMode,
  required bool hasActiveRemoteNode,
  required bool hasSelectRemoteTarget,
  required bool isBusy,
  required bool hasPendingPermission,
  required BusySubmitBehavior busySubmitBehavior,
  required bool hasQueuePrompt,
  required bool hasInstantSend,
  required ShellAssistantProvider? shellAssistant,
  required String? workspacePath,
  required void Function(VoidCallback fn) mutateState,
  required VoidCallback onSyncPopoverOverlay,
  required ValueChanged<SlashCommandEntry> onApplySlashCommand,
  required ValueChanged<SessionReferenceOption> onApplyMentionSession,
  required ValueChanged<WorkspaceContextItem> onApplyMentionItem,
  required bool Function({required bool up}) onHandleHistoryArrow,
  required Future<void> Function() onOpenFocusMode,
  required VoidCallback onClearWorkflowMode,
  required VoidCallback onClearRemoteTarget,
  required VoidCallback onSubmitShellCommand,
  required VoidCallback onSubmitIfReady,
  required VoidCallback onQueueCurrentDraft,
  required VoidCallback onInstantSendCurrentDraft,
}) {
  final isKeyDown = event is KeyDownEvent;
  final isKeyRepeat = event is KeyRepeatEvent;
  if (!isKeyDown && !isKeyRepeat) return KeyEventResult.ignored;

  // CJK IME safety (M4-E): never intercept keys while OS IME is composing.
  final composing = controller.value.composing;
  if (composing.isValid && !composing.isCollapsed) {
    return KeyEventResult.ignored;
  }

  if (popovers.hasSlashPopover) {
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      mutateState(() => popovers.moveSlashSelection(1));
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      mutateState(() => popovers.moveSlashSelection(-1));
      return KeyEventResult.handled;
    }
    if (isKeyDown && event.logicalKey == LogicalKeyboardKey.escape) {
      mutateState(() => popovers.dismissSlashForText(controller.text));
      onSyncPopoverOverlay();
      return KeyEventResult.handled;
    }
    if (isKeyDown &&
        (event.logicalKey == LogicalKeyboardKey.tab ||
            event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
      onApplySlashCommand(
        popovers.slashCatalog.entries[popovers.slashSelectedIndex],
      );
      return KeyEventResult.handled;
    }
  }

  if (popovers.hasMentionPopover) {
    if (isKeyDown && event.logicalKey == LogicalKeyboardKey.escape) {
      mutateState(() => popovers.dismissMentionForText(controller.text));
      onSyncPopoverOverlay();
      return KeyEventResult.handled;
    }
    if (popovers.mentionTotalCount > 0) {
      if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
        mutateState(() => popovers.moveMentionSelection(1));
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
        mutateState(() => popovers.moveMentionSelection(-1));
        return KeyEventResult.handled;
      }
      if (isKeyDown &&
          (event.logicalKey == LogicalKeyboardKey.tab ||
              event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
        final selIdx = popovers.mentionSelectedIndex;
        final sessionCount = popovers.mentionSessionMatches.length;
        if (selIdx < sessionCount) {
          onApplyMentionSession(popovers.mentionSessionMatches[selIdx]);
        } else {
          onApplyMentionItem(popovers.mentionMatches[selIdx - sessionCount]);
        }
        return KeyEventResult.handled;
      }
    }
  }

  if (popovers.hasShellCompletionPopover) {
    final items = popovers.shellCompletion!.items;
    final count = items.length;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      mutateState(() => popovers.moveShellCompletionSelection(1));
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      mutateState(() => popovers.moveShellCompletionSelection(-1));
      return KeyEventResult.handled;
    }
    if (isKeyDown && event.logicalKey == LogicalKeyboardKey.escape) {
      mutateState(popovers.clearShellCompletionState);
      onSyncPopoverOverlay();
      return KeyEventResult.handled;
    }
    if (isKeyDown &&
        (event.logicalKey == LogicalKeyboardKey.tab ||
            event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
      popovers.applyShellCompletionItem(
        controller: controller,
        item: items[popovers.shellCompletionSelectedIndex.clamp(0, count - 1)],
        onRequestFocus: focusNode.requestFocus,
      );
      return KeyEventResult.handled;
    }
  }

  if (!popovers.hasAnyPopover) {
    if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
        onHandleHistoryArrow(up: true)) {
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
        onHandleHistoryArrow(up: false)) {
      return KeyEventResult.handled;
    }
  }

  if (!isKeyDown) return KeyEventResult.ignored;

  final primaryDown = Platform.isMacOS
      ? HardwareKeyboard.instance.isMetaPressed
      : HardwareKeyboard.instance.isControlPressed;
  if (primaryDown && !HardwareKeyboard.instance.isAltPressed) {
    final shift = HardwareKeyboard.instance.isShiftPressed;
    if (!shift && event.logicalKey == LogicalKeyboardKey.keyV) {
      if (ClipboardImageReader.hasNonTextAttachmentSync()) {
        unawaited(attachments.pasteClipboardAttachments());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (!shift && event.logicalKey == LogicalKeyboardKey.keyB) {
      if (controller.text.isEmpty) {
        return KeyEventResult.ignored;
      }
      MarkdownInputActions.wrapSelection(controller, '**', '**');
      return KeyEventResult.handled;
    }
    if (!shift && event.logicalKey == LogicalKeyboardKey.keyI) {
      MarkdownInputActions.wrapSelection(controller, '*', '*');
      return KeyEventResult.handled;
    }
    if (!shift && event.logicalKey == LogicalKeyboardKey.keyE) {
      MarkdownInputActions.wrapSelection(controller, '`', '`');
      return KeyEventResult.handled;
    }
    if (shift && event.logicalKey == LogicalKeyboardKey.keyE) {
      unawaited(onOpenFocusMode());
      return KeyEventResult.handled;
    }
    if (shift && event.logicalKey == LogicalKeyboardKey.keyK) {
      unawaited(MarkdownInputActions.insertLink(controller));
      return KeyEventResult.handled;
    }
  }

  if (popovers.shellMode != null) {
    if (event.logicalKey == LogicalKeyboardKey.tab &&
        !HardwareKeyboard.instance.isControlPressed &&
        !HardwareKeyboard.instance.isMetaPressed &&
        !HardwareKeyboard.instance.isAltPressed) {
      unawaited(
        popovers.triggerShellTabCompletion(
          controller: controller,
          shellAssistant: shellAssistant,
          workspacePath: workspacePath,
          onRequestFocus: focusNode.requestFocus,
        ),
      );
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      mutateState(() {
        history.reset();
        popovers.exitShellMode(controller);
      });
      onSyncPopoverOverlay();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace &&
        controller.text.isEmpty) {
      mutateState(() {
        if (popovers.shellMode == ComposerShellMode.localOnly) {
          popovers.setShellMode(ComposerShellMode.agentAware);
        } else {
          popovers.exitShellMode(controller);
        }
      });
      onSyncPopoverOverlay();
      return KeyEventResult.handled;
    }
  }

  if (activeWorkflowMode != null &&
      controller.text.isEmpty &&
      (event.logicalKey == LogicalKeyboardKey.backspace ||
          event.logicalKey == LogicalKeyboardKey.escape)) {
    onClearWorkflowMode();
    return KeyEventResult.handled;
  }

  if (heroMode &&
      hasActiveRemoteNode &&
      hasSelectRemoteTarget &&
      controller.text.isEmpty &&
      (event.logicalKey == LogicalKeyboardKey.backspace ||
          event.logicalKey == LogicalKeyboardKey.escape)) {
    onClearRemoteTarget();
    return KeyEventResult.handled;
  }

  final isEnter =
      event.logicalKey == LogicalKeyboardKey.enter ||
      event.logicalKey == LogicalKeyboardKey.numpadEnter;
  if (!isEnter) return KeyEventResult.ignored;

  if (popovers.shellMode != null) {
    if (HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    onSubmitShellCommand();
    return KeyEventResult.handled;
  }

  if (HardwareKeyboard.instance.isControlPressed ||
      HardwareKeyboard.instance.isMetaPressed) {
    if (isBusy) {
      if (busySubmitBehavior == BusySubmitBehavior.enterQueuesCtrlEnterSteers) {
        if (hasInstantSend) {
          onInstantSendCurrentDraft();
          return KeyEventResult.handled;
        }
      } else if (hasQueuePrompt) {
        onQueueCurrentDraft();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    onSubmitIfReady();
    return KeyEventResult.handled;
  }

  if (HardwareKeyboard.instance.isShiftPressed) {
    if (MarkdownInputActions.handleSmartNewline(controller)) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  if (hasPendingPermission &&
      controller.text.trim().isEmpty &&
      attachments.isEmpty) {
    return KeyEventResult.ignored;
  }

  if (isBusy) {
    if (busySubmitBehavior == BusySubmitBehavior.enterSteersCtrlEnterQueues) {
      if (hasInstantSend) {
        onInstantSendCurrentDraft();
      } else {
        onQueueCurrentDraft();
      }
    } else {
      onQueueCurrentDraft();
    }
    return KeyEventResult.handled;
  }

  onSubmitIfReady();
  return KeyEventResult.handled;
}

/// Handles keyboard shortcuts while Markdown draft preview mode is active
/// (`Esc` back to editor, `Cmd/Ctrl+Shift+E` focus dialog, `Enter`/`Ctrl+Enter`
/// submit/queue/steer).
KeyEventResult handleComposerPreviewKeyEvent({
  required KeyEvent event,
  required TextEditingController controller,
  required bool hasAttachments,
  required bool isBusy,
  required bool hasPendingPermission,
  required BusySubmitBehavior busySubmitBehavior,
  required bool hasInstantSend,
  required Future<void> Function() onOpenFocusMode,
  required VoidCallback onExitPreview,
  required VoidCallback onSubmitIfReady,
  required VoidCallback onQueueCurrentDraft,
  required VoidCallback onInstantSendCurrentDraft,
}) {
  if (event is! KeyDownEvent) return KeyEventResult.ignored;
  final primaryDown = Platform.isMacOS
      ? HardwareKeyboard.instance.isMetaPressed
      : HardwareKeyboard.instance.isControlPressed;
  if (primaryDown &&
      !HardwareKeyboard.instance.isAltPressed &&
      HardwareKeyboard.instance.isShiftPressed &&
      event.logicalKey == LogicalKeyboardKey.keyE) {
    unawaited(onOpenFocusMode());
    return KeyEventResult.handled;
  }
  if (event.logicalKey == LogicalKeyboardKey.escape) {
    onExitPreview();
    return KeyEventResult.handled;
  }
  final isEnter =
      event.logicalKey == LogicalKeyboardKey.enter ||
      event.logicalKey == LogicalKeyboardKey.numpadEnter;
  if (isEnter && !HardwareKeyboard.instance.isShiftPressed) {
    final hasCtrlOrMeta =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (!hasCtrlOrMeta &&
        hasPendingPermission &&
        controller.text.trim().isEmpty &&
        !hasAttachments) {
      return KeyEventResult.ignored;
    }
    if (isBusy) {
      final steerOnEnter =
          busySubmitBehavior == BusySubmitBehavior.enterSteersCtrlEnterQueues;
      final wantSteer = hasCtrlOrMeta ? !steerOnEnter : steerOnEnter;
      if (wantSteer && hasInstantSend) {
        onInstantSendCurrentDraft();
      } else {
        onQueueCurrentDraft();
      }
      return KeyEventResult.handled;
    }
    onSubmitIfReady();
    return KeyEventResult.handled;
  }
  return KeyEventResult.ignored;
}
