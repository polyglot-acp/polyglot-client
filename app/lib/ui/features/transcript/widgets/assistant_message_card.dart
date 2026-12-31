import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart' show WorkspacePathCatalog;
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart'
    show PolyglotSessionPortalTarget;

import '../../../../agents/agent_registry.dart';
import '../../../../infra/desktop_window.dart';
import '../../../../infra/file_preview_loader.dart';
import '../../../../l10n/l10n.dart';
import '../../../../session/goal_format.dart';
import '../../../../session/transcript_models.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../../../design/primitives.dart';
import '../../../design/provider_icon.dart';
import '../../preview/image_lightbox_dialog.dart';
import '../../settings/settings_primitives.dart';
import '../branch_entries_view.dart';
import '../turn_stats_footer.dart';
import 'merged_branch_group_card.dart';
import 'remote_catalog_detail_widgets.dart';
import 'transcript_entry_primitives.dart';

/// Renders an assistant turn response including optional multi-model header,
/// landed-branch provenance chip, landed trace, markdown body, goal outcome pill,
/// and per-turn stats footer.
final class AssistantMessageCard extends StatelessWidget {
  const AssistantMessageCard({
    super.key,
    required this.state,
    required this.entries,
    required this.index,
    required this.message,
    required this.workspacePath,
    this.workspacePathCatalog = WorkspacePathCatalog.empty,
    required this.isSessionBusy,
    required this.isActiveTurnGoalRun,
    required this.expandedEntryIds,
    required this.selectedTextByEntryId,
    required this.buildCopyText,
    required this.onEnqueueTurnQuote,
    required this.onOpenDiffInReview,
    this.activeGoal,
    this.agentRegistry,
    this.showChainOfThought = true,
    this.onOpenTurnGraph,
    this.onOpenSessionPortal,
    this.onOpenFileLink,
    this.onOpenImageLightbox,
    this.remoteFileLoader,
    this.onTraceExpandedChanged,
    this.remoteCatalogForTrace,
  });

  final SessionSnapshot state;
  final List<TranscriptEntry> entries;
  final int index;
  final AssistantMessageEntry message;
  final String workspacePath;
  final WorkspacePathCatalog workspacePathCatalog;
  final bool isSessionBusy;
  final bool isActiveTurnGoalRun;
  final Set<String> expandedEntryIds;
  final Map<String, String> selectedTextByEntryId;
  final String Function() buildCopyText;
  final void Function({
    required AssistantMessageEntry message,
    required String quotedText,
    required int turnIndex,
  })
  onEnqueueTurnQuote;
  final ValueChanged<String> onOpenDiffInReview;
  final GoalSnapshot? activeGoal;
  final AgentRegistry? agentRegistry;
  final bool showChainOfThought;
  final void Function(String? targetSessionId, String? targetBranchId)?
  onOpenTurnGraph;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final void Function(List<LightboxImageItem> items, {int initialIndex})?
  onOpenImageLightbox;
  final RemoteAssetPreviewLoader? remoteFileLoader;
  final void Function(String traceEntryId, bool expanded)?
  onTraceExpandedChanged;
  final RemoteCatalogEntryBinding? Function(String traceEntryId)?
  remoteCatalogForTrace;

  @override
  Widget build(BuildContext context) {
    String? prevAgentId;
    String? prevModelId;
    for (var i = index - 1; i >= 0; i--) {
      final prior = entries[i];
      if (prior is AssistantMessageEntry) {
        prevAgentId = prior.agentId;
        prevModelId = prior.modelId;
        break;
      }
    }

    final changedFromPrev =
        prevAgentId != null &&
        (prevAgentId != message.agentId ||
            (prevModelId != null &&
                message.modelId != null &&
                prevModelId != message.modelId));

    // In a multi-provider / multi-model relay thread, also label the initial
    // assistant turn so every participating provider's contribution is clear
    // (single-model threads remain completely headerless). Uses snapshot-level
    // Expando memoization so index 0/1 never rescans 10k entries on scroll.
    final isFirstInMultiModelThread =
        prevAgentId == null && state.isMultiModelThread;

    var hasLaterAssistantInTurn = false;
    var hasNextTurn = false;
    for (var i = index + 1; i < entries.length; i++) {
      final next = entries[i];
      if (next is UserPromptEntry ||
          next is ProviderHandoffEntry ||
          next is CompactionEntry ||
          next is ChildCompletionEntry) {
        hasNextTurn = true;
        break;
      }
      if (next is AssistantMessageEntry) {
        hasLaterAssistantInTurn = true;
        break;
      }
    }
    final isLastAssistantInTurn =
        !hasLaterAssistantInTurn && (hasNextTurn || !isSessionBusy);
    final hasTurnMetrics =
        message.turnUsage != null ||
        (message.turnDurationMs != null && message.turnDurationMs! > 0);
    final showTurnFooter =
        !message.isStreaming && (isLastAssistantInTurn || hasTurnMetrics);

    final showProviderHeader =
        (changedFromPrev || isFirstInMultiModelThread) &&
        message.agentId != null;

    final detectedOutcome = message.isStreaming
        ? null
        : GoalPromptFormat.detectOutcome(message.text);
    final goalOutcome =
        detectedOutcome ??
        (!message.isStreaming &&
                isLastAssistantInTurn &&
                !hasNextTurn &&
                !isSessionBusy &&
                activeGoal?.status == GoalStatus.complete &&
                isActiveTurnGoalRun
            ? GoalOutcome.completed
            : null);

    var turnIndex = 0;
    for (var i = 0; i <= index; i++) {
      if (entries[i] is UserPromptEntry) turnIndex++;
    }

    final md = MemoizedMarkdownBody(
      key: ValueKey<String>(message.id),
      data: message.text,
      isStreaming: message.isStreaming,
      workspacePath: workspacePath,
      onOpenFileLink: onOpenFileLink,
      remoteFileLoader: remoteFileLoader,
      onOpenImage: (urlOrPath) => openTranscriptImageTarget(
        urlOrPath,
        workspacePath: workspacePath,
        onOpenFileLink: onOpenFileLink,
        onOpenImageLightbox: onOpenImageLightbox,
      ),
      onQuoteSelection: (quoted) => onEnqueueTurnQuote(
        message: message,
        quotedText: quoted,
        turnIndex: turnIndex,
      ),
      onSelectionTextChanged: (selected) {
        if (selected.isEmpty) {
          selectedTextByEntryId.remove(message.id);
        } else {
          selectedTextByEntryId[message.id] = selected;
        }
      },
    );

    final footer = showTurnFooter
        ? TurnStatsFooter(
            usage: message.turnUsage,
            durationMs: message.turnDurationMs,
            modelLabel: showProviderHeader ? null : message.modelLabel,
            hasCopyableText: message.text.trim().isNotEmpty,
            buildCopyText: buildCopyText,
            onQuoteTurn: message.text.trim().isNotEmpty
                ? () {
                    final activeSel = selectedTextByEntryId[message.id]?.trim();
                    final text = (activeSel != null && activeSel.isNotEmpty)
                        ? activeSel
                        : buildCopyText();
                    onEnqueueTurnQuote(
                      message: message,
                      quotedText: text,
                      turnIndex: turnIndex,
                    );
                  }
                : null,
          )
        : null;

    final landedBranchId = message.summaryOfBranchId;
    final provenanceChip = landedBranchId != null
        ? _LandedBranchProvenance(
            state: state,
            message: message,
            branchId: landedBranchId,
            agentRegistry: agentRegistry,
            onOpenTurnGraph: onOpenTurnGraph,
          )
        : null;

    final visibleLandedTrace = showChainOfThought
        ? message.landedTrace
        : message.landedTrace
              .where((e) => e is! ThoughtEntry)
              .toList(growable: false);
    final hasLandedTrace = visibleLandedTrace.isNotEmpty;
    final hasMarkdownBody = message.text.trim().isNotEmpty || !hasLandedTrace;
    final landedTraceWidget = hasLandedTrace
        ? LandedTraceView(
            key: ValueKey<String>('landed-trace-${message.id}'),
            entries: visibleLandedTrace,
            workspacePath: workspacePath,
            workspacePathCatalog: workspacePathCatalog,
            expandedThoughtIds: expandedEntryIds,
            expandedToolIds: expandedEntryIds,
            keyPrefix: 'landed-trace-${message.id}',
            sourceBranchId: landedBranchId,
            initialExpanded: message.text.trim().isEmpty,
            showChainOfThought: showChainOfThought,
            onOpenInTurnGraph: onOpenTurnGraph,
            onOpenSessionPortal: onOpenSessionPortal,
            onOpenFileLink: onOpenFileLink,
            onOpenImage: (urlOrPath) => openTranscriptImageTarget(
              urlOrPath,
              workspacePath: workspacePath,
              onOpenFileLink: onOpenFileLink,
              onOpenImageLightbox: onOpenImageLightbox,
            ),
            onOpenDiffInReview: onOpenDiffInReview,
            remoteFileLoader: remoteFileLoader,
            onThoughtExpandedChanged: onTraceExpandedChanged,
            onToolExpandedChanged: onTraceExpandedChanged,
            remoteCatalogForTrace: remoteCatalogForTrace,
          )
        : null;

    final isTextIncomplete =
        state.remoteCatalog?.entryMeta(message.id)?.isTextIncomplete ?? false;

    final body =
        (provenanceChip == null &&
            landedTraceWidget == null &&
            !isTextIncomplete &&
            goalOutcome == null &&
            footer == null)
        ? md
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (provenanceChip != null) ...[
                SelectionContainer.disabled(child: provenanceChip),
                const SizedBox(height: 6),
              ],
              if (landedTraceWidget != null) ...[
                landedTraceWidget,
                if (hasMarkdownBody) const SizedBox(height: 4),
              ],
              if (hasMarkdownBody) md,
              if (isTextIncomplete) ...[
                const SizedBox(height: 6),
                RemoteCatalogIncompleteBanner(entryKey: message.id),
              ],
              if (goalOutcome != null) ...[
                const SizedBox(height: 10),
                SelectionContainer.disabled(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: GoalOutcomePill(outcome: goalOutcome),
                  ),
                ),
              ],
              ?footer,
            ],
          );

    if (!showProviderHeader) {
      return body;
    }

    final colors = context.colors;
    final providerName =
        agentRegistry?.adapterById(message.agentId!)?.name ??
        switch (message.agentId) {
          'codex' => 'Codex',
          'grok' => 'Grok',
          'agy' => 'Antigravity',
          _ => message.agentId!,
        };
    final modelText = message.modelLabel;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SelectionContainer.disabled(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 7),
            child: Row(
              children: [
                ProviderIcon.forAgentId(
                  message.agentId!,
                  size: 12.5,
                  branded: true,
                ),
                const SizedBox(width: 6),
                Flexible(
                  flex: 1,
                  child: Text(
                    providerName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      colors.textSecondary,
                      size: 11.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                if (modelText != null && modelText.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Flexible(
                    flex: 2,
                    child: Text(
                      '· $modelText',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.mono(
                        colors.textMuted,
                        size: 10.5,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        body,
      ],
    );
  }
}

final class _LandedBranchProvenance extends StatelessWidget {
  const _LandedBranchProvenance({
    required this.state,
    required this.message,
    required this.branchId,
    this.agentRegistry,
    this.onOpenTurnGraph,
  });

  final SessionSnapshot state;
  final AssistantMessageEntry message;
  final String branchId;
  final AgentRegistry? agentRegistry;
  final void Function(String? targetSessionId, String? targetBranchId)?
  onOpenTurnGraph;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final branch = state.sideBranches
        .where((b) => b.branchId == branchId)
        .firstOrNull;
    final agentId = branch?.agentProfileId ?? message.agentId;
    final agentName = agentId == null
        ? null
        : (agentId.isEmpty
              ? ''
              : resolveTranscriptAgentName(agentRegistry, agentId));
    final rawTitle = branch?.title?.trim();
    final branchLabel = (rawTitle != null && rawTitle.isNotEmpty)
        ? (agentName != null && rawTitle != agentName
              ? '$agentName · $rawTitle'
              : rawTitle)
        : (agentName ?? branchId);
    final landedBy = message.landedBy ?? branch?.landedBy;

    return Wrap(
      key: ValueKey<String>('mainline-provenance-$branchId'),
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.65),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ForkBranchGlyph(color: colors.accentPrimary, size: 11.5),
              if (agentId != null) ...[
                const SizedBox(width: 5),
                ProviderIcon.forAgentId(agentId, size: 11.5, branded: true),
              ],
              const SizedBox(width: 5),
              Text(
                l10n.branchProvenanceLandedFrom(branchLabel),
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 11,
                  weight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
        if (landedBy == BranchLandedBy.agent)
          SettingsStatusBadge(
            label: l10n.branchStripReturnedByAgent,
            tone: SettingsTone.success,
            icon: PolyglotIcons.check,
          )
        else if (landedBy == BranchLandedBy.auto)
          SettingsStatusBadge(
            label: l10n.branchStripAutoLanded,
            tone: SettingsTone.accent,
          ),
        if (onOpenTurnGraph != null)
          PolyglotChip(
            key: ValueKey<String>('mainline-provenance-inspect-$branchId'),
            onTap: () => onOpenTurnGraph!(state.id, branchId),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
            borderRadius: 6,
            backgroundColor: colors.bgAccentSubtle,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l10n.branchMergedInspectSource,
                  style: PolyglotTypography.uiLabel(
                    colors.accentPrimary,
                    size: 10.5,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 3),
                Icon(
                  Icons.north_east_rounded,
                  size: 10.5,
                  color: colors.accentPrimary,
                ),
              ],
            ),
          ),
      ],
    );
  }
}
