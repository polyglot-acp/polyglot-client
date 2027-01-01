import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../agents/agent_registry.dart';
import '../../../../agents/composer_attachment.dart';
import '../../../../infra/hub_protocol.dart';
import '../../../../services/app_settings.dart';
import '../../../../services/composer_history_service.dart';
import '../../../../services/shell_assistant_service.dart';
import '../../../../services/skills_registry.dart';
import '../../../../services/workspace_service.dart';
import '../../../../session/session_controller.dart';
import '../../../../session/transcript_models.dart';
import '../../../design/polyglot_theme.dart';
import '../../approval/approval_bar.dart';
import '../../composer/broadcast_config_tray.dart';
import '../../composer/composer_bar.dart';
import '../../composer/composer_overlays.dart';
import '../../question/question_prompt_card.dart';

/// Docked bottom container for `TranscriptView` hosting the animated
/// [ApprovalBar] / [QuestionPromptCard] slot and the [ComposerBar], plus
/// permission keyboard shortcuts when an approval is pending.
final class TranscriptBottomDock extends StatelessWidget {
  const TranscriptBottomDock({
    super.key,
    required this.controller,
    required this.composerController,
    required this.composerFocusNode,
    required this.state,
    required this.recentWorkspaces,
    required this.onOpenDiffInReview,
    required this.effectiveAttachmentInbox,
    required this.pendingForkAnchor,
    required this.onCancelFork,
    required this.onExecuteInlineFork,
    this.agentRegistry,
    this.onSelectModel,
    this.onSwitchProviderModel,
    this.onAddCustomAgent,
    this.onSelectThoughtLevel,
    this.onToggleFastMode,
    this.onSelectMode,
    this.onToggleCollaborationPlan,
    this.onOpenUsage,
    this.busySubmitBehavior = BusySubmitBehavior.enterQueuesCtrlEnterSteers,
    this.defaultBroadcastSingleRound = true,
    this.defaultBranchReturnPolicy = BranchReturnPolicy.direct,
    this.savedBroadcastTargets = const <BroadcastTargetSlot>[],
    this.onSavedBroadcastTargetsChanged,
    this.requireBranchBypassConsent = false,
    this.onDismissBranchBypassConsent,
    this.skillsRegistry,
    this.onUniversalCommand,
    this.droppedFilesStream,
    this.availableSessions = const <SessionReferenceOption>[],
    this.existingSessionIds,
    this.shellAssistant,
    this.remoteShellTargetLabel,
    this.remoteAgents,
    this.remoteSkills,
    this.remoteCommands,
    this.onUploadRemoteFile,
    this.onAbortRemoteFileTransfer,
    this.inputHistory,
    this.showTelemetryStatusBar = true,
  });

  final SessionController controller;
  final TextEditingController composerController;
  final FocusNode composerFocusNode;
  final SessionSnapshot state;
  final List<WorkspaceEntry> recentWorkspaces;
  final ValueChanged<String> onOpenDiffInReview;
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
  final AgentRegistry? agentRegistry;
  final ValueChanged<String>? onSelectModel;
  final void Function(String agentId, String? modelId)? onSwitchProviderModel;
  final VoidCallback? onAddCustomAgent;
  final ValueChanged<String>? onSelectThoughtLevel;
  final ValueChanged<bool>? onToggleFastMode;
  final ValueChanged<String>? onSelectMode;
  final ValueChanged<bool>? onToggleCollaborationPlan;
  final VoidCallback? onOpenUsage;
  final BusySubmitBehavior busySubmitBehavior;
  final bool defaultBroadcastSingleRound;
  final BranchReturnPolicy defaultBranchReturnPolicy;
  final List<BroadcastTargetSlot> savedBroadcastTargets;
  final ValueChanged<List<BroadcastTargetSlot>>? onSavedBroadcastTargetsChanged;
  final bool requireBranchBypassConsent;
  final VoidCallback? onDismissBranchBypassConsent;
  final SkillsRegistry? skillsRegistry;
  final void Function(String actionId, String args)? onUniversalCommand;
  final Stream<List<String>>? droppedFilesStream;
  final List<SessionReferenceOption> availableSessions;
  final Set<String>? existingSessionIds;
  final ShellAssistantProvider? shellAssistant;
  final String? remoteShellTargetLabel;
  final List<HubRemoteAgent>? remoteAgents;
  final List<PolyglotSkill>? remoteSkills;
  final List<AvailableCommand>? remoteCommands;
  final RemoteFileUploader? onUploadRemoteFile;
  final RemoteFileTransferAborter? onAbortRemoteFileTransfer;
  final ComposerHistoryService? inputHistory;
  final bool showTelemetryStatusBar;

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
                            controller.respondToPermission(
                              PermissionSelected(optionId),
                            ),
                        onCancel: () => controller.respondToPermission(
                          const PermissionCancelled(),
                        ),
                        onViewFullDiff: onOpenDiffInReview,
                        remoteApprovalDetail: state.remoteCatalog
                            ?.approvalDetail(pending.approvalId),
                        onLoadMoreDetail: pending.approvalId != null
                            ? () => unawaited(
                                controller.loadMoreRemoteApprovalDetail(
                                  pending.approvalId!,
                                ),
                              )
                            : null,
                      )
                    : (state.pendingQuestion != null
                          ? QuestionPromptCard(
                              prompt: state.pendingQuestion!,
                              onSubmit: (answers) => unawaited(
                                controller.submitQuestionAnswers(answers),
                              ),
                              onDismiss: () => controller
                                  .dismissPendingQuestion(decline: false),
                              onDecline: () => controller
                                  .dismissPendingQuestion(decline: true),
                            )
                          : const SizedBox.shrink()),
              ),
              ComposerBar(
                controller: composerController,
                focusNode: composerFocusNode,
                heroMode: false,
                agentId: controller.profile.id,
                agentName: controller.profile.name,
                providerKind: controller.profile.providerKind,
                agentRegistry: agentRegistry,
                remoteAgents: remoteAgents ?? const <HubRemoteAgent>[],
                isAgentReady: state.isConnected || state.error == null,
                isBusy: state.isBusy,
                workspacePath: state.workspacePath,
                recentWorkspaces: recentWorkspaces,
                onSubmit: (text, attachments) => unawaited(
                  controller.sendPrompt(
                    text,
                    attachments: attachments,
                    skillsRegistry: skillsRegistry,
                  ),
                ),
                onStop: controller.cancelTurn,
                defaultBroadcastSingleRound: defaultBroadcastSingleRound,
                defaultBranchReturnPolicy: defaultBranchReturnPolicy,
                savedBroadcastTargets: savedBroadcastTargets,
                onSavedBroadcastTargetsChanged: onSavedBroadcastTargetsChanged,
                requireBranchBypassConsent: requireBranchBypassConsent,
                onDismissBranchBypassConsent: onDismissBranchBypassConsent,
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
                      controller.broadcastPrompt(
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
                    (onSelectModel ?? (v) => unawaited(controller.selectModel(v)))
                        .call(id),
                onSwitchProviderModel: onSwitchProviderModel,
                onAddCustomAgent: onAddCustomAgent,
                thoughtLevelConfigOption: state.thoughtLevelConfigOption,
                onSelectThoughtLevel: (level) =>
                    (onSelectThoughtLevel ??
                            (v) => unawaited(controller.selectThoughtLevel(v)))
                        .call(level),
                speedConfigOption: state.speedConfigOption,
                isFastModeEnabled: state.isFastModeEnabled,
                onToggleFastMode: (enabled) =>
                    (onToggleFastMode ??
                            (v) => unawaited(controller.setFastMode(v)))
                        .call(enabled),
                modeLabel: state.currentModeLabel,
                currentModeId: state.currentModeId,
                availableModes: state.availableModes,
                onSelectMode: (modeId) =>
                    (onSelectMode ?? (v) => unawaited(controller.selectMode(v)))
                        .call(modeId),
                collaborationModeConfigOption:
                    state.collaborationModeConfigOption,
                isCollaborationPlanEnabled: state.isCollaborationPlanEnabled,
                onToggleCollaborationPlan: (enabled) =>
                    (onToggleCollaborationPlan ??
                            (v) => unawaited(
                              controller.setCollaborationPlanMode(v),
                            ))
                        .call(enabled),
                availableCommands: controller.isRemoteMirror
                    ? (remoteCommands ?? const <AvailableCommand>[])
                    : state.availableCommands,
                hubSkills: controller.isRemoteMirror
                    ? (remoteSkills ?? const <PolyglotSkill>[])
                    : (skillsRegistry?.skills ?? const <PolyglotSkill>[]),
                availableSessions: availableSessions,
                existingSessionIds: existingSessionIds,
                attachmentInbox: effectiveAttachmentInbox,
                shellAssistant: shellAssistant,
                remoteShellTargetLabel: controller.isRemoteMirror
                    ? remoteShellTargetLabel
                    : null,
                inputHistory: inputHistory,
                onRunShellCommand: (cmd, {required sharedWithAgent}) =>
                    unawaited(
                      controller.runLocalShellCommand(
                        cmd,
                        sharedWithAgent: sharedWithAgent,
                      ),
                    ),
                onUniversalCommand: onUniversalCommand,
                droppedFilesStream: droppedFilesStream,
                onUploadRemoteFile: controller.isRemoteMirror
                    ? onUploadRemoteFile
                    : null,
                onAbortRemoteFileTransfer: controller.isRemoteMirror
                    ? onAbortRemoteFileTransfer
                    : null,
                activeGoal: state.activeGoal,
                onControlGoal: (action) =>
                    unawaited(controller.controlGoal(action)),
                contextUsed: state.usage.contextUsed,
                contextSize: state.usage.contextSize,
                contextEffectiveLimit: state.usage.effectiveCompactLimit,
                contextUsagePendingRefresh:
                    state.usage.contextUsagePendingRefresh,
                showContextMeter: !showTelemetryStatusBar,
                onOpenUsage: onOpenUsage,
                hasPendingPermission: pending != null,
                hasPendingQuestion: state.pendingQuestion != null,
                queuedPrompts: state.queuedPrompts,
                isQueuePaused: state.isQueuePaused,
                queuePauseReason: state.queuePauseReason,
                steerPhase: state.steerPhase,
                steerBuffer: state.steerBuffer,
                backgroundTasks: state.activeBackgroundTasks,
                onCancelBackgroundTask: (taskId) =>
                    unawaited(controller.cancelBackgroundTask(taskId)),
                busySubmitBehavior: busySubmitBehavior,
                supportsNativeSteer: controller.supportsNativeSteer,
                onQueuePrompt: (text, attachments, wfMode) =>
                    controller.enqueuePrompt(
                      text,
                      attachments: attachments,
                      workflowModeName: wfMode,
                      skillsRegistry: skillsRegistry,
                    ),
                onInstantSend: (text, attachments) => unawaited(
                  controller.instantSendPrompt(
                    text,
                    attachments: attachments,
                    skillsRegistry: skillsRegistry,
                  ),
                ),
                onForceInterruptSteer: () =>
                    unawaited(controller.forceInterruptSteer()),
                onRemoveQueuedPrompt: controller.removeQueuedPrompt,
                onClearQueuedPrompts: controller.clearQueuedPrompts,
                onPauseQueue: controller.pauseQueue,
                onResumeQueue: () => unawaited(
                  controller.resumeQueue(skillsRegistry: skillsRegistry),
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
  required SessionController controller,
  required TextEditingController composerController,
  required Widget child,
}) {
  if (pending == null) return child;
  final isMac = Platform.isMacOS;

  void allowOnce() {
    if (composerController.text.trim().isNotEmpty) return;
    final allow = pending.request.primaryAllowOption;
    if (allow != null) {
      controller.respondToPermission(PermissionSelected(allow.optionId));
    }
  }

  void allowAlways() {
    final allow =
        pending.request.primaryAllowAlwaysOption ??
        pending.request.primaryAllowOption;
    if (allow != null) {
      controller.respondToPermission(PermissionSelected(allow.optionId));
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
          controller.respondToPermission(PermissionSelected(reject.optionId));
        } else {
          controller.respondToPermission(const PermissionCancelled());
        }
      },
    },
    child: child,
  );
}
