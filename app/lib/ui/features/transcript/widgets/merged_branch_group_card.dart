import 'package:material_ui/material_ui.dart';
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
import 'transcript_entry_primitives.dart';

/// Resolves a human-readable provider display name for [agentId] from [agentRegistry]
/// with built-in provider fallbacks.
String resolveTranscriptAgentName(
  AgentRegistry? agentRegistry,
  String? agentId,
) {
  if (agentId == null || agentId.isEmpty) return 'agent';
  return agentRegistry?.adapterById(agentId)?.name ??
      agentRegistry?.profiles
          .where((p) => p.id == agentId)
          .firstOrNull
          ?.name ??
      switch (agentId) {
        'codex' => 'Codex',
        'grok' => 'Grok',
        'agy' => 'Antigravity',
        _ => agentId,
      };
}

/// Aerospace converged mainline merge group container for 2+ consecutive
/// active mainline replies sharing one `mergeGroupId` (ADR 0007 v2 `#1`, `#4`).
final class MergedBranchGroupCard extends StatelessWidget {
  const MergedBranchGroupCard({
    super.key,
    required this.state,
    required this.entries,
    required this.group,
    required this.workspacePath,
    required this.expandedEntryIds,
    required this.selectedTextByEntryId,
    required this.sideBySide,
    required this.onSideBySideChanged,
    required this.onEnqueueTurnQuote,
    required this.onOpenDiffInReview,
    this.agentRegistry,
    this.showChainOfThought = true,
    this.onOpenTurnGraph,
    this.onOpenSessionPortal,
    this.onOpenFileLink,
    this.onOpenImageLightbox,
    this.remoteFileLoader,
  });

  final SessionSnapshot state;
  final List<TranscriptEntry> entries;
  final MergedGroupDisplayRow group;
  final String workspacePath;
  final Set<String> expandedEntryIds;
  final Map<String, String> selectedTextByEntryId;
  final bool sideBySide;
  final ValueChanged<bool> onSideBySideChanged;
  final void Function({
    required AssistantMessageEntry message,
    required String quotedText,
    required int turnIndex,
  })
  onEnqueueTurnQuote;
  final ValueChanged<String> onOpenDiffInReview;
  final bool showChainOfThought;
  final AgentRegistry? agentRegistry;
  final void Function(String? targetSessionId, String? targetBranchId)?
  onOpenTurnGraph;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final void Function(List<LightboxImageItem> items, {int initialIndex})?
  onOpenImageLightbox;
  final RemoteAssetPreviewLoader? remoteFileLoader;

  String _resolveParticipantName(AssistantMessageEntry msg) {
    final modelLabel = msg.modelLabel?.trim();
    if (modelLabel != null && modelLabel.isNotEmpty) return modelLabel;
    final bid = msg.summaryOfBranchId;
    final branchTitle = bid != null
        ? state.sideBranches
              .where((b) => b.branchId == bid)
              .firstOrNull
              ?.title
              ?.trim()
        : null;
    if (branchTitle != null && branchTitle.isNotEmpty) return branchTitle;
    return resolveTranscriptAgentName(agentRegistry, msg.agentId);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final messages = group.messages;

    var turnIndex = 0;
    for (var i = 0; i <= group.firstEntryIndex; i++) {
      if (entries[i] is UserPromptEntry) turnIndex++;
    }

    final names = messages.map(_resolveParticipantName).join(' + ');
    final firstLandedBy = messages.first.landedBy;
    final uniformLandedBy =
        firstLandedBy != null &&
            messages.every((m) => m.landedBy == firstLandedBy)
        ? firstLandedBy
        : null;

    Widget buildModelPanel(AssistantMessageEntry msg) {
      final participantName = _resolveParticipantName(msg);
      final agentName = resolveTranscriptAgentName(agentRegistry, msg.agentId);
      final cleanText = GoalPromptFormat.stripHtmlComments(msg.text).trim();
      final sourceBranchId = msg.summaryOfBranchId;

      return Container(
        key: ValueKey<String>('merged-group-panel-${msg.id}'),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: colors.bgElevated,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: colors.borderSubtle.withValues(alpha: 0.65),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SelectionContainer.disabled(
              child: Row(
                children: [
                  if (msg.agentId != null && msg.agentId!.isNotEmpty) ...[
                    ProviderIcon.forAgentId(
                      msg.agentId!,
                      size: 12.5,
                      branded: true,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Text(
                      participantName == agentName
                          ? participantName
                          : '$agentName · $participantName',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 11.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (sourceBranchId != null &&
                      sourceBranchId.isNotEmpty &&
                      onOpenTurnGraph != null) ...[
                    const SizedBox(width: 6),
                    PolyglotChip(
                      key: ValueKey<String>(
                        'merged-group-inspect-$sourceBranchId',
                      ),
                      onTap: () => onOpenTurnGraph!(state.id, sourceBranchId),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6.5,
                        vertical: 2,
                      ),
                      borderRadius: 5,
                      backgroundColor: colors.bgSubtle,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            l10n.branchMergedInspectSource,
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 10,
                              weight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(width: 3),
                          Icon(
                            Icons.north_east_rounded,
                            size: 10,
                            color: colors.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (showChainOfThought
                ? msg.landedTrace.isNotEmpty
                : msg.landedTrace.any((e) => e is! ThoughtEntry)) ...[
              LandedTraceView(
                key: ValueKey<String>('landed-trace-${msg.id}'),
                entries: msg.landedTrace,
                workspacePath: workspacePath,
                expandedThoughtIds: expandedEntryIds,
                expandedToolIds: expandedEntryIds,
                keyPrefix: 'merged-landed-trace-${msg.id}',
                sourceBranchId: sourceBranchId,
                initialExpanded: cleanText.isEmpty,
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
              ),
              if (cleanText.isNotEmpty) const SizedBox(height: 4),
            ],
            if (cleanText.isNotEmpty ||
                (showChainOfThought
                    ? msg.landedTrace.isEmpty
                    : msg.landedTrace.every((e) => e is ThoughtEntry)))
              MemoizedMarkdownBody(
                key: ValueKey<String>('merged-md-${msg.id}'),
                data: msg.text,
                isStreaming: msg.isStreaming,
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
                  message: msg,
                  quotedText: quoted,
                  turnIndex: turnIndex,
                ),
                onSelectionTextChanged: (selected) {
                  if (selected.isEmpty) {
                    selectedTextByEntryId.remove(msg.id);
                  } else {
                    selectedTextByEntryId[msg.id] = selected;
                  }
                },
              ),
            TurnStatsFooter(
              key: ValueKey<String>('merged-stats-${msg.id}'),
              usage: msg.turnUsage,
              durationMs: msg.turnDurationMs,
              modelLabel: msg.modelLabel,
              compact: true,
              hasCopyableText: cleanText.isNotEmpty,
              buildCopyText: () => cleanText,
              onQuoteTurn: cleanText.isNotEmpty
                  ? () {
                      final activeSel = selectedTextByEntryId[msg.id]?.trim();
                      final text = (activeSel != null && activeSel.isNotEmpty)
                          ? activeSel
                          : cleanText;
                      onEnqueueTurnQuote(
                        message: msg,
                        quotedText: text,
                        turnIndex: turnIndex,
                      );
                    }
                  : null,
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final canSideBySide = constraints.maxWidth >= 540;
        final effectiveSideBySide = canSideBySide && sideBySide;

        final panelWidgets = <Widget>[
          if (effectiveSideBySide)
            for (var i = 0; i < messages.length; i += 2) ...[
              if (i > 0) const SizedBox(height: 8),
              if (i + 1 < messages.length)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: buildModelPanel(messages[i])),
                    const SizedBox(width: 8),
                    Expanded(child: buildModelPanel(messages[i + 1])),
                  ],
                )
              else
                buildModelPanel(messages[i]),
            ]
          else
            for (var i = 0; i < messages.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              buildModelPanel(messages[i]),
            ],
        ];

        return Container(
          key: ValueKey<String>('merged-group-${group.mergeGroupId}'),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: colors.statusOk.withValues(alpha: isDark ? 0.34 : 0.28),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 2.5,
                child: ColoredBox(color: colors.statusOk),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(13, 10, 11, 11),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SelectionContainer.disabled(
                      child: Row(
                        children: [
                          ForkBranchGlyph(color: colors.statusOk, size: 13),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              l10n.branchMergedGroupTitle(names),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 12,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (uniformLandedBy == BranchLandedBy.auto) ...[
                            const SizedBox(width: 6),
                            SettingsStatusBadge(
                              label: l10n.branchStripAutoLanded,
                              tone: SettingsTone.accent,
                            ),
                          ] else if (uniformLandedBy ==
                              BranchLandedBy.agent) ...[
                            const SizedBox(width: 6),
                            SettingsStatusBadge(
                              label: l10n.branchStripReturnedByAgent,
                              tone: SettingsTone.success,
                              icon: PolyglotIcons.check,
                            ),
                          ],
                          if (canSideBySide) ...[
                            const SizedBox(width: 8),
                            SettingsSegmentedControl<bool>(
                              key: ValueKey<String>(
                                'merged-group-view-toggle-${group.mergeGroupId}',
                              ),
                              value: effectiveSideBySide,
                              onElevatedSurface: false,
                              items: [
                                (true, l10n.branchMergedViewSideBySide),
                                (false, l10n.branchMergedViewStacked),
                              ],
                              onChanged: onSideBySideChanged,
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 9),
                    ...panelWidgets,
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
