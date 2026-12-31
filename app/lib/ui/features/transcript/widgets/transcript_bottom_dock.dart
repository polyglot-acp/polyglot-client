import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../agents/composer_attachment.dart';
import '../../../../infra/hub_protocol.dart';
import '../../../../services/app_settings.dart';
import '../../../../session/skill_models.dart';
import '../../../../session/transcript_models.dart';
import '../../../design/polyglot_theme.dart';
import '../../approval/approval_bar.dart';
import '../../composer/broadcast_config_tray.dart';
import '../../composer/composer_bar.dart';
import '../../composer/composer_overlays.dart';
import '../../question/question_prompt_card.dart';
import '../transcript_view.dart';

/// Docked bottom container for [TranscriptView] hosting the animated
/// [ApprovalBar] / [QuestionPromptCard] slot and the [ComposerBar], plus
/// permission keyboard shortcuts when an approval is pending.
final class TranscriptBottomDock extends StatelessWidget {
  const TranscriptBottomDock({
    super.key,
    required this.view,
    required this.state,
    required this.effectiveAttachmentInbox,
    required this.pendingForkAnchor,
    required this.onCancelFork,
    required this.onExecuteInlineFork,
  });

  final TranscriptView view;
  final SessionSnapshot state;
  final ComposerAttachmentInbox effectiveAttachmentInbox;
  final ComposerForkAnchor? pendingForkAnchor;
  final VoidCallback onCancelFork;
  final Future<void> Function({
    required ComposerForkAnchor anchor,
    required String? prompt,
    required List<BroadcastTargetSlot> slots,
    required bool autoLand,
    required BranchReturnPolicy returnPolicy,
    required List<ComposerAttachment> attachments,
  })
  onExecuteInlineFork;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final pending = state.pendingPermission;
    return Container(
      padding: const EdgeInsets.fromLTRB(32, 8, 32, 18),
      color: colors.bgCanvas,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 740),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedSize(
                duration: PolyglotMotion.normal(context),
                curve: PolyglotMotion.easeOut,
                alignment: Alignment.bottomCenter,
                child: pending != null
                    ? ApprovalBar(
                        pending: pending,
                        workspacePath: state.workspacePath,
                        onSelectOption: (optionId) =>
                            view.controller.respondToPermission(
                              PermissionSelected(optionId),
                            ),
                        onCancel: () => view.controller.respondToPermission(
                          const PermissionCancelled(),
                        ),
                        onViewFullDiff: view.onOpenDiffInReview,
                        remoteApprovalDetail: state.remoteCatalog
                            ?.approvalDetail(pending.approvalId),
                        onLoadMoreDetail: pending.approvalId != null
                            ? () => unawaited(
                                view.controller.loadMoreRemoteApprovalDetail(
                                  pending.approvalId!,
                                ),
                              )
                            : null,
                      )
                    : (state.pendingQuestion != null
                          ? QuestionPromptCard(
                              prompt: state.pendingQuestion!,
                              onSubmit: (answers) => unawaited(
                                view.controller.submitQuestionAnswers(answers),
                              ),
                              onDismiss: () => view.controller
                                  .dismissPendingQuestion(decline: false),
                              onDecline: () => view.controller
                                  .dismissPendingQuestion(decline: true),
                            )
                          : const SizedBox.shrink()),
              ),
              ComposerBar(
                controller: view.composerController,
                focusNode: view.composerFocusNode,
                heroMode: false,
                agentId: view.controller.profile.id,
                agentName: view.controller.profile.name,
                providerKind: view.controller.profile.providerKind,
                agentRegistry: view.agentRegistry,
                remoteAgents: view.remoteAgents ?? const <HubRemoteAgent>[],
                isAgentReady: state.isConnected || state.error == null,
                isBusy: state.isBusy,
                workspacePath: state.workspacePath,
                recentWorkspaces: view.recentWorkspaces,
                onSubmit: (text, attachments) => unawaited(
                  view.controller.sendPrompt(
                    text,
                    attachments: attachments,
                    skillsRegistry: view.skillsRegistry,
                  ),
                ),
                onStop: view.controller.cancelTurn,
                defaultBroadcastSingleRound: view.defaultBroadcastSingleRound,
                defaultBranchReturnPolicy: view.defaultBranchReturnPolicy,
                savedBroadcastTargets: view.savedBroadcastTargets,
                onSavedBroadcastTargetsChanged:
                    view.onSavedBroadcastTargetsChanged,
                requireBranchBypassConsent: view.requireBranchBypassConsent,
                onDismissBranchBypassConsent: view.onDismissBranchBypassConsent,
                pendingForkAnchor: pendingForkAnchor,
                onCancelFork: onCancelFork,
                onForkSubmit:
                    (
                      anchor,
                      prompt,
                      slots, {
                      required autoLand,
                      required returnPolicy,
                      attachments = const <ComposerAttachment>[],
                    }) => unawaited(
                      onExecuteInlineFork(
                        anchor: anchor,
                        prompt: prompt,
                        slots: slots,
                        autoLand: autoLand,
                        returnPolicy: returnPolicy,
                        attachments: attachments,
                      ),
                    ),
                onBroadcast:
                    (
                      text,
                      slots, {
                      required autoLand,
                      required returnPolicy,
                      required singleRound,
                      attachments = const <ComposerAttachment>[],
                    }) => unawaited(
                      view.controller.broadcastPrompt(
                        prompt: text,
                        targets: slots
                            .take(kMaxBroadcastTargets)
                            .map((s) => s.toBranchTargetSpec())
                            .toList(growable: false),
                        autoLand: autoLand,
                        returnPolicy: returnPolicy,
                        maxRounds: returnPolicy.isDirectMode ? 1 : null,
                        attachments: attachments,
                      ),
                    ),
                modelLabel: state.currentModelLabel,
                modelConfigOption: state.modelConfigOption,
                legacyModels: state.models,
                onSelectModel: (id) =>
                    (view.onSelectModel ??
                            (v) => unawaited(view.controller.selectModel(v)))
                        .call(id),
                onSwitchProviderModel: view.onSwitchProviderModel,
                onAddCustomAgent: view.onAddCustomAgent,
                thoughtLevelConfigOption: state.thoughtLevelConfigOption,
                onSelectThoughtLevel: (level) =>
                    (view.onSelectThoughtLevel ??
                            (v) => unawaited(
                              view.controller.selectThoughtLevel(v),
                            ))
                        .call(level),
                speedConfigOption: state.speedConfigOption,
                isFastModeEnabled: state.isFastModeEnabled,
                onToggleFastMode: (enabled) =>
                    (view.onToggleFastMode ??
                            (v) => unawaited(view.controller.setFastMode(v)))
                        .call(enabled),
                modeLabel: state.currentModeLabel,
                currentModeId: state.currentModeId,
                availableModes: state.availableModes,
                onSelectMode: (modeId) =>
                    (view.onSelectMode ??
                            (v) => unawaited(view.controller.selectMode(v)))
                        .call(modeId),
                collaborationModeConfigOption:
                    state.collaborationModeConfigOption,
                isCollaborationPlanEnabled: state.isCollaborationPlanEnabled,
                onToggleCollaborationPlan: (enabled) =>
                    (view.onToggleCollaborationPlan ??
                            (v) => unawaited(
                              view.controller.setCollaborationPlanMode(v),
                            ))
                        .call(enabled),
                availableCommands: view.controller.isRemoteMirror
                    ? (view.remoteCommands ?? const <AvailableCommand>[])
                    : state.availableCommands,
                hubSkills: view.controller.isRemoteMirror
                    ? (view.remoteSkills ?? const <PolyglotSkill>[])
                    : (view.skillsRegistry?.skills ?? const <PolyglotSkill>[]),
                availableSessions: view.availableSessions,
                existingSessionIds: view.existingSessionIds,
                attachmentInbox: effectiveAttachmentInbox,
                shellAssistant: view.shellAssistant,
                remoteShellTargetLabel: view.controller.isRemoteMirror
                    ? view.remoteShellTargetLabel
                    : null,
                inputHistory: view.inputHistory,
                onRunShellCommand: (cmd, {required sharedWithAgent}) =>
                    unawaited(
                      view.controller.runLocalShellCommand(
                        cmd,
                        sharedWithAgent: sharedWithAgent,
                      ),
                    ),
                onUniversalCommand: view.onUniversalCommand,
                droppedFilesStream: view.droppedFilesStream,
                onUploadRemoteFile: view.controller.isRemoteMirror
                    ? view.onUploadRemoteFile
                    : null,
                onAbortRemoteFileTransfer: view.controller.isRemoteMirror
                    ? view.onAbortRemoteFileTransfer
                    : null,
                activeGoal: state.activeGoal,
                onControlGoal: (action) =>
                    unawaited(view.controller.controlGoal(action)),
                contextUsed: state.usage.contextUsed,
                contextSize: state.usage.contextSize,
                contextEffectiveLimit: state.usage.effectiveCompactLimit,
                contextUsagePendingRefresh:
                    state.usage.contextUsagePendingRefresh,
                showContextMeter: !view.showTelemetryStatusBar,
                onOpenUsage: view.onOpenUsage,
                hasPendingPermission: pending != null,
                hasPendingQuestion: state.pendingQuestion != null,
                queuedPrompts: state.queuedPrompts,
                isQueuePaused: state.isQueuePaused,
                queuePauseReason: state.queuePauseReason,
                steerPhase: state.steerPhase,
                steerBuffer: state.steerBuffer,
                backgroundTasks: state.activeBackgroundTasks,
                onCancelBackgroundTask: (taskId) =>
                    unawaited(view.controller.cancelBackgroundTask(taskId)),
                busySubmitBehavior: view.busySubmitBehavior,
                supportsNativeSteer: view.controller.supportsNativeSteer,
                onQueuePrompt: (text, attachments, wfMode) =>
                    view.controller.enqueuePrompt(
                      text,
                      attachments: attachments,
                      workflowModeName: wfMode,
                      skillsRegistry: view.skillsRegistry,
                    ),
                onInstantSend: (text, attachments) => unawaited(
                  view.controller.instantSendPrompt(
                    text,
                    attachments: attachments,
                    skillsRegistry: view.skillsRegistry,
                  ),
                ),
                onForceInterruptSteer: () =>
                    unawaited(view.controller.forceInterruptSteer()),
                onRemoveQueuedPrompt: view.controller.removeQueuedPrompt,
                onClearQueuedPrompts: view.controller.clearQueuedPrompts,
                onPauseQueue: view.controller.pauseQueue,
                onResumeQueue: () => unawaited(
                  view.controller.resumeQueue(
                    skillsRegistry: view.skillsRegistry,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Wraps [child] with Enter / Cmd+Enter / Esc permission shortcuts whenever
/// [pending] is non-null. Enter / NumpadEnter (`allowOnce`) fires only when
/// the composer text input is empty; Cmd/Ctrl+Enter (`allowAlways`) and Esc
/// (`reject`/`cancel`) fire regardless of composer text.
Widget wrapTranscriptPermissionShortcuts({
  required PendingPermission? pending,
  required TranscriptView view,
  required Widget child,
}) {
  if (pending == null) return child;
  final isMac = Platform.isMacOS;

  void allowOnce() {
    if (view.composerController.text.trim().isNotEmpty) return;
    final allow = pending.request.primaryAllowOption;
    if (allow != null) {
      view.controller.respondToPermission(PermissionSelected(allow.optionId));
    }
  }

  void allowAlways() {
    final allow =
        pending.request.primaryAllowAlwaysOption ??
        pending.request.primaryAllowOption;
    if (allow != null) {
      view.controller.respondToPermission(PermissionSelected(allow.optionId));
    }
  }

  return CallbackShortcuts(
    bindings: <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.enter): allowOnce,
      const SingleActivator(LogicalKeyboardKey.numpadEnter): allowOnce,
      SingleActivator(
        LogicalKeyboardKey.enter,
        meta: isMac,
        control: !isMac,
      ): allowAlways,
      SingleActivator(
        LogicalKeyboardKey.numpadEnter,
        meta: isMac,
        control: !isMac,
      ): allowAlways,
      const SingleActivator(LogicalKeyboardKey.escape): () {
        final reject = pending.request.primaryRejectOption;
        if (reject != null) {
          view.controller.respondToPermission(
            PermissionSelected(reject.optionId),
          );
        } else {
          view.controller.respondToPermission(const PermissionCancelled());
        }
      },
    },
    child: child,
  );
}
