import 'dart:io';

import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../agents/composer_attachment.dart';
import '../../../../infra/hub_protocol.dart';
import '../../../../l10n/l10n.dart';
import '../../../../services/app_settings.dart';
import '../../../../session/slash_command_catalog.dart';
import '../../../../session/transcript_models.dart';
import '../../../design/polyglot_theme.dart';
import '../composer_overlays.dart';
import '../controllers/composer_popover_coordinator.dart';
import '../prompt_queue_tray.dart';
import 'composer_menu_primitives.dart';
import 'composer_status_pills.dart';

/// Renders the Hero or Docked composer input surface including animated focus
/// border, shell/remote/workflow pills, staged attachment & quote lists,
/// Markdown draft preview vs multiline [TextField], toolbar slot, and primary
/// action cluster.
///
/// Origin: ADR 0010 (Wave 2c) — extracted from `ComposerBar.build` and
/// `ComposerBar._buildTextField` so visual surface layout stays decoupled from
/// draft submission and lifecycle orchestration.
final class ComposerInputSurface extends StatelessWidget {
  const ComposerInputSurface({
    super.key,
    required this.heroMode,
    required this.focused,
    required this.markdownPreviewMode,
    required this.isBusy,
    required this.hasPendingPermission,
    required this.supportsNativeSteer,
    required this.busySubmitBehavior,
    required this.hasQueueOrInstantSend,
    required this.agentName,
    required this.workspacePath,
    required this.controller,
    required this.focusNode,
    required this.previewFocusNode,
    required this.shellMode,
    required this.remoteShellTargetLabel,
    required this.activeRemoteNode,
    required this.activeWorkflowMode,
    required this.nonQuoteAttachments,
    required this.quoteAttachments,
    required this.latestAddedQuoteId,
    required this.existingSessionIds,
    required this.actionButton,
    required this.toolbar,
    required this.onEditorKeyEvent,
    required this.onPreviewKeyEvent,
    required this.onToggleShellMode,
    required this.onExitShellMode,
    required this.onOpenWorkspaceMenu,
    required this.onExitRemoteUplink,
    required this.onClearWorkflowMode,
    required this.onTapAttachment,
    required this.onRetryUpload,
    required this.onRemoveAttachment,
    required this.onQuoteCommentChanged,
    required this.onSubmitFromQuote,
  });

  final bool heroMode;
  final bool focused;
  final bool markdownPreviewMode;
  final bool isBusy;
  final bool hasPendingPermission;
  final bool supportsNativeSteer;
  final BusySubmitBehavior busySubmitBehavior;
  final bool hasQueueOrInstantSend;
  final String agentName;
  final String? workspacePath;
  final TextEditingController controller;
  final FocusNode focusNode;
  final FocusNode previewFocusNode;
  final ComposerShellMode? shellMode;
  final String? remoteShellTargetLabel;
  final HubNodeInfo? activeRemoteNode;
  final ComposerWorkflowMode? activeWorkflowMode;
  final List<ComposerAttachment> nonQuoteAttachments;
  final List<ComposerAttachment> quoteAttachments;
  final String? latestAddedQuoteId;
  final Set<String>? existingSessionIds;
  final Widget actionButton;
  final Widget toolbar;
  final FocusOnKeyEventCallback onEditorKeyEvent;
  final FocusOnKeyEventCallback onPreviewKeyEvent;
  final VoidCallback onToggleShellMode;
  final VoidCallback onExitShellMode;
  final VoidCallback onOpenWorkspaceMenu;
  final VoidCallback onExitRemoteUplink;
  final VoidCallback onClearWorkflowMode;
  final ValueChanged<ComposerAttachment> onTapAttachment;
  final ValueChanged<String> onRetryUpload;
  final ValueChanged<String> onRemoveAttachment;
  final void Function(String id, String comment) onQuoteCommentChanged;
  final VoidCallback onSubmitFromQuote;

  String _busyHintText(AppLocalizations l10n) {
    if (!hasQueueOrInstantSend) {
      return l10n.composerHintResponding;
    }
    final modEnter = Platform.isMacOS ? '⌘Enter' : 'Ctrl+Enter';
    final steerWord = supportsNativeSteer
        ? l10n.composerSteerActionWord
        : l10n.composerInterruptActionWord;
    if (busySubmitBehavior == BusySubmitBehavior.enterSteersCtrlEnterQueues) {
      return l10n.composerBusyHintSteer(steerWord, modEnter);
    }
    return l10n.composerBusyHintQueue(modEnter, steerWord);
  }

  List<Widget> _buildHeaderPillsAndAttachments({
    required bool isRemoteUplink,
  }) => <Widget>[
    if (shellMode != null)
      ComposerShellModePill(
        mode: shellMode!,
        remoteShellTargetLabel: remoteShellTargetLabel,
        onToggleMode: onToggleShellMode,
        onExitShell: onExitShellMode,
      ),
    if (shellMode == null && isRemoteUplink)
      ComposerRemoteUplinkPill(
        node: activeRemoteNode!,
        onOpenWorkspaceMenu: onOpenWorkspaceMenu,
        onExitRemote: onExitRemoteUplink,
      ),
    if (activeWorkflowMode != null)
      ComposerWorkflowModePill(
        mode: activeWorkflowMode!,
        onClear: onClearWorkflowMode,
      ),
    if (nonQuoteAttachments.isNotEmpty)
      ComposerAttachmentStrip(
        attachments: nonQuoteAttachments,
        onTapAttachment: onTapAttachment,
        onRetryUpload: onRetryUpload,
        onRemove: onRemoveAttachment,
        existingSessionIds: existingSessionIds,
      ),
    if (quoteAttachments.isNotEmpty)
      ComposerQuoteCommentList(
        quotes: quoteAttachments,
        autoFocusQuoteId: latestAddedQuoteId,
        onCommentChanged: onQuoteCommentChanged,
        onTapQuote: onTapAttachment,
        onRemove: onRemoveAttachment,
        onSubmit: onSubmitFromQuote,
        existingSessionIds: existingSessionIds,
      ),
  ];

  Widget _buildTextField(
    BuildContext context,
    PolyglotColors colors, {
    required int minLines,
    required int maxLines,
  }) {
    final l10n = context.l10n;
    final isShell = shellMode != null;
    final shellAccent = shellMode == ComposerShellMode.localOnly
        ? colors.accentSecondary
        : colors.accentPrimary;
    final field = Focus(
      onKeyEvent: onEditorKeyEvent,
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        mouseCursor: SystemMouseCursors.text,
        minLines: minLines,
        maxLines: maxLines,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        style: isShell
            ? PolyglotTypography.mono(
                colors.textPrimary,
                size: heroMode ? 13.5 : 12.5,
              )
            : PolyglotTypography.body(
                colors.textPrimary,
                size: heroMode ? 15 : 13.5,
              ),
        decoration: InputDecoration(
          isDense: true,
          border: InputBorder.none,
          contentPadding: EdgeInsets.zero,
          hintText: isShell
              ? (shellMode == ComposerShellMode.localOnly
                    ? l10n.composerHintPrivateShell
                    : l10n.composerHintSharedShell)
              : (hasPendingPermission
                    ? l10n.composerHintAwaitingPermission
                    : (isBusy
                          ? _busyHintText(l10n)
                          : (activeWorkflowMode != null
                                ? activeWorkflowMode!.hintText
                                : (heroMode
                                      ? (activeRemoteNode != null
                                            ? l10n.composerHintRemoteHero(
                                                activeRemoteNode!.name,
                                              )
                                            : l10n.composerHintHero)
                                      : l10n.composerHintDocked(agentName))))),
          hintStyle: isShell
              ? PolyglotTypography.mono(
                  colors.textMuted,
                  size: heroMode ? 13 : 12,
                )
              : PolyglotTypography.body(
                  heroMode ? colors.textSecondary : colors.textMuted,
                  size: heroMode ? 15 : 13.5,
                ),
        ),
      ),
    );
    return Row(
      key: const ValueKey<String>('composer-text-row'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isShell)
          Padding(
            key: const ValueKey<String>('composer-shell-prompt-prefix'),
            padding: EdgeInsets.only(top: heroMode ? 2 : 1.5, right: 8),
            child: Text(
              shellMode == ComposerShellMode.localOnly ? '!! \$' : '! \$',
              style: PolyglotTypography.mono(
                shellAccent,
                size: heroMode ? 13.5 : 12.5,
                weight: FontWeight.w700,
              ),
            ),
          ),
        Expanded(
          key: const ValueKey<String>('composer-input-expanded'),
          child: field,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final isRemoteUplink = heroMode && shellMode == null && activeRemoteNode != null;
    final uplinkAccent = composerDeepSpaceAccent(context);
    final shellAccent = shellMode == ComposerShellMode.localOnly
        ? colors.accentSecondary
        : colors.accentPrimary;
    final surfaceColor = shellMode != null
        ? Color.alphaBlend(
            shellAccent.withValues(alpha: isDark ? 0.08 : 0.045),
            colors.bgElevated,
          )
        : isRemoteUplink
        ? Color.alphaBlend(
            uplinkAccent.withValues(alpha: isDark ? 0.095 : 0.048),
            colors.bgElevated,
          )
        : colors.bgElevated;
    final restingBorderColor = shellMode != null
        ? shellAccent.withValues(alpha: isDark ? 0.52 : 0.48)
        : isRemoteUplink
        ? uplinkAccent.withValues(alpha: isDark ? 0.56 : 0.48)
        : (heroMode
              ? colors.borderStrong.withValues(alpha: 0.85)
              : colors.borderSubtle.withValues(alpha: 0.7));
    final focusBorderColor = shellMode != null
        ? shellAccent.withValues(alpha: isDark ? 0.75 : 0.72)
        : isRemoteUplink
        ? uplinkAccent.withValues(alpha: isDark ? 0.84 : 0.76)
        : colors.accentPrimary.withValues(alpha: isDark ? 0.48 : 0.45);
    final radius = BorderRadius.circular(heroMode ? 16 : 14);

    final heroGlowAccent = isRemoteUplink ? uplinkAccent : colors.accentPrimary;
    final heroShadows = heroMode
        ? (isDark
              ? [
                  BoxShadow(
                    color: heroGlowAccent.withValues(
                      alpha: isRemoteUplink ? 0.16 : 0.11,
                    ),
                    blurRadius: isRemoteUplink ? 38 : 34,
                  ),
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.42),
                    offset: const Offset(0, 14),
                    blurRadius: 32,
                    spreadRadius: -8,
                  ),
                ]
              : [
                  BoxShadow(
                    color: const Color(0xFF403324).withValues(alpha: 0.09),
                    offset: const Offset(0, 12),
                    blurRadius: 30,
                    spreadRadius: -6,
                  ),
                  BoxShadow(
                    color: heroGlowAccent.withValues(
                      alpha: isRemoteUplink ? 0.10 : 0.05,
                    ),
                    offset: const Offset(0, 2),
                    blurRadius: isRemoteUplink ? 16 : 10,
                  ),
                ])
        : const <BoxShadow>[];

    final headerChildren = _buildHeaderPillsAndAttachments(
      isRemoteUplink: isRemoteUplink,
    );
    final hasHeroHeader = headerChildren.isNotEmpty;

    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: surfaceColor,
              borderRadius: radius,
              border: Border.all(
                color: restingBorderColor,
                width: heroMode || shellMode != null ? 1.15 : 1.0,
              ),
              boxShadow: heroShadows,
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: focused ? 1.0 : 0.0,
              duration: PolyglotMotion.fast(context),
              curve: PolyglotMotion.easeOut,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: focusBorderColor,
                    width: heroMode || shellMode != null ? 1.3 : 1.1,
                  ),
                ),
              ),
            ),
          ),
        ),
        if (heroMode)
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hasHeroHeader)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 15, 16, 0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: headerChildren,
                  ),
                ),
              MouseRegion(
                cursor: markdownPreviewMode
                    ? MouseCursor.defer
                    : SystemMouseCursors.text,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: markdownPreviewMode
                      ? null
                      : () => focusNode.requestFocus(),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      hasHeroHeader ? 0 : 15,
                      16,
                      16,
                    ),
                    child: markdownPreviewMode
                        ? ComposerMarkdownDraftPreview(
                            focusNode: previewFocusNode,
                            onKeyEvent: onPreviewKeyEvent,
                            text: controller.text,
                            workspacePath: workspacePath,
                            minHeight: 54,
                            maxHeight: 180,
                          )
                        : _buildTextField(
                            context,
                            colors,
                            minLines: 2,
                            maxLines: 7,
                          ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Row(
                  children: [
                    Expanded(child: toolbar),
                    const SizedBox(width: 8),
                    actionButton,
                  ],
                ),
              ),
            ],
          )
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ...headerChildren,
                Row(
                  key: const ValueKey<String>('composer-docked-input-row'),
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: MouseRegion(
                        cursor: markdownPreviewMode
                            ? MouseCursor.defer
                            : SystemMouseCursors.text,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: markdownPreviewMode
                              ? null
                              : () => focusNode.requestFocus(),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: markdownPreviewMode
                                ? ComposerMarkdownDraftPreview(
                                    focusNode: previewFocusNode,
                                    onKeyEvent: onPreviewKeyEvent,
                                    text: controller.text,
                                    workspacePath: workspacePath,
                                    minHeight: 28,
                                    maxHeight: 160,
                                  )
                                : _buildTextField(
                                    context,
                                    colors,
                                    minLines: 1,
                                    maxLines: 6,
                                  ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    actionButton,
                  ],
                ),
                const SizedBox(height: 6),
                toolbar,
              ],
            ),
          ),
      ],
    );
  }
}

/// Stacked status and queue trays displayed directly above the composer input
/// surface (goal control, unsupported slash-command switch notice, background
/// tasks, steer buffer, prompt queue, and animated broadcast/fork config tray).
///
/// Origin: ADR 0010 (Wave 2c) — extracted from `ComposerBar.build`.
final class ComposerStatusTrays extends StatelessWidget {
  const ComposerStatusTrays({
    super.key,
    required this.heroMode,
    required this.activeGoal,
    required this.onControlGoal,
    required this.unsupportedNotice,
    required this.showUnsupportedBanner,
    required this.onSwitchUnsupportedProvider,
    required this.backgroundTasks,
    this.onCancelBackgroundTask,
    required this.steerPhase,
    required this.steerBuffer,
    required this.onForceInterruptSteer,
    required this.queuedPrompts,
    required this.isQueuePaused,
    required this.queuePauseReason,
    required this.isQueueBlockedByPendingPrompt,
    required this.onEditQueuedItem,
    required this.onRemoveQueuedPrompt,
    required this.onClearQueuedPrompts,
    required this.onPauseQueue,
    required this.onResumeQueue,
    required this.showBroadcastTray,
    required this.broadcastTrayBuilder,
  });

  final bool heroMode;
  final GoalSnapshot? activeGoal;
  final ValueChanged<String>? onControlGoal;
  final UnsupportedCommandNotice? unsupportedNotice;
  final bool showUnsupportedBanner;
  final VoidCallback onSwitchUnsupportedProvider;
  final List<BackgroundTaskItem> backgroundTasks;
  final ValueChanged<String>? onCancelBackgroundTask;
  final SteerPhase steerPhase;
  final List<QueuedPromptItem> steerBuffer;
  final VoidCallback? onForceInterruptSteer;
  final List<QueuedPromptItem> queuedPrompts;
  final bool isQueuePaused;
  final PromptQueuePauseReason queuePauseReason;
  final bool isQueueBlockedByPendingPrompt;
  final ValueChanged<QueuedPromptItem> onEditQueuedItem;
  final ValueChanged<String>? onRemoveQueuedPrompt;
  final VoidCallback? onClearQueuedPrompts;
  final VoidCallback? onPauseQueue;
  final VoidCallback? onResumeQueue;
  final bool showBroadcastTray;
  final Widget Function() broadcastTrayBuilder;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!heroMode &&
            activeGoal != null &&
            activeGoal!.status != GoalStatus.idle &&
            onControlGoal != null)
          ActiveGoalControlStrip(goal: activeGoal!, onAction: onControlGoal!),
        if (showUnsupportedBanner && unsupportedNotice != null)
          UnsupportedCommandBanner(
            notice: unsupportedNotice!,
            onSwitchProvider: onSwitchUnsupportedProvider,
          ),
        if (!heroMode && backgroundTasks.isNotEmpty)
          BackgroundTasksStrip(
            tasks: backgroundTasks,
            onCancelTask: onCancelBackgroundTask,
          ),
        if (!heroMode &&
            (steerPhase != SteerPhase.idle || steerBuffer.isNotEmpty))
          SteerBufferStrip(
            phase: steerPhase,
            bufferedPrompts: steerBuffer,
            onForceInterrupt: onForceInterruptSteer,
          ),
        if (!heroMode && queuedPrompts.isNotEmpty)
          PromptQueueTray(
            items: queuedPrompts,
            isPaused: isQueuePaused,
            pauseReason: queuePauseReason,
            isBlockedByPendingPrompt: isQueueBlockedByPendingPrompt,
            onEditItem: onEditQueuedItem,
            onRemoveItem: (id) => onRemoveQueuedPrompt?.call(id),
            onClearAll: () => onClearQueuedPrompts?.call(),
            onPauseQueue: () => onPauseQueue?.call(),
            onResumeQueue: () => onResumeQueue?.call(),
          ),
        AnimatedSize(
          duration: PolyglotMotion.normal(context),
          curve: PolyglotMotion.easeOut,
          alignment: Alignment.bottomCenter,
          child: showBroadcastTray
              ? broadcastTrayBuilder()
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}
