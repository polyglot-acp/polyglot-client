import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart' show WorkspacePathCatalog;
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart'
    show PolyglotSessionPortalTarget;

import '../../../infra/desktop_window.dart';
import '../../../infra/file_preview_loader.dart';
import '../../../session/goal_format.dart';
import '../../../session/transcript_models.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import 'markdown_view.dart';
import 'thought_row.dart';
import 'tool_call_row.dart';
import 'turn_stats_footer.dart';
import 'widgets/child_completion_capsule.dart';
import 'widgets/remote_catalog_detail_widgets.dart';

sealed class _BranchRenderSegment {
  const _BranchRenderSegment();
}

final class _SingleBranchEntrySegment extends _BranchRenderSegment {
  const _SingleBranchEntrySegment(this.entry);
  final TranscriptEntry entry;
}

final class _TraceClusterSegment extends _BranchRenderSegment {
  const _TraceClusterSegment(this.entries);
  final List<TranscriptEntry> entries;
}

/// Single-source-of-truth Aerospace side-branch transcript renderer shared by
/// both [AnchorSideBranchesStrip] and [TurnGraphTab]'s Branch Inspector
/// (ADR 0007 v2 `#11`, `#13`):
/// - Groups consecutive reasoning (`ThoughtEntry`) + tool (`ToolCallEntry`)
///   steps into collapsible Aerospace trace clusters while preserving direct
///   [PolyglotThoughtRow] (with Markdown + Kapton-gold rail) and [ToolCallRow]
///   fidelity.
/// - Renders mainline-parity [TurnStatsFooter] (`tokens / duration / model`,
///   Copy, and Quote) beneath settled assistant turns.
/// - Routes `polyglot_branch_peek` `Open in Turn Graph` callbacks with exact
///   `(targetSessionId, targetBranchId)` without clobbering `readBranchId`.
final class SideBranchEntriesView extends StatelessWidget {
  const SideBranchEntriesView({
    super.key,
    required this.branch,
    required this.entries,
    required this.workspacePath,
    this.workspacePathCatalog = WorkspacePathCatalog.empty,
    required this.agentNameResolver,
    required this.expandedThoughtIds,
    required this.expandedToolIds,
    this.keyPrefix = 'branch',
    this.showChainOfThought = true,
    this.onThoughtExpandedChanged,
    this.onToolExpandedChanged,
    this.onOpenInTurnGraph,
    this.onOpenSessionPortal,
    this.resolveNodeName,
    this.onOpenFileLink,
    this.onOpenImage,
    this.onOpenDiffInReview,
    this.onQuoteText,
    this.remoteFileLoader,
  });

  final SideBranch branch;
  final List<TranscriptEntry> entries;
  final String workspacePath;
  final WorkspacePathCatalog workspacePathCatalog;
  final String Function(String agentId) agentNameResolver;
  final Set<String> expandedThoughtIds;
  final Set<String> expandedToolIds;
  final String keyPrefix;
  final bool showChainOfThought;
  final void Function(String entryId, bool expanded)? onThoughtExpandedChanged;
  final void Function(String entryId, bool expanded)? onToolExpandedChanged;
  final void Function(String? targetSessionId, String? targetBranchId)?
  onOpenInTurnGraph;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;
  final String? Function(String nodeId)? resolveNodeName;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final ValueChanged<String>? onOpenImage;
  final ValueChanged<String>? onOpenDiffInReview;
  final void Function(AssistantMessageEntry message, String quotedText)?
  onQuoteText;
  final RemoteAssetPreviewLoader? remoteFileLoader;

  static List<_BranchRenderSegment> _segmentEntries(
    List<TranscriptEntry> entries,
  ) {
    final segments = <_BranchRenderSegment>[];
    var i = 0;
    while (i < entries.length) {
      final entry = entries[i];
      if (entry is ThoughtEntry || entry is ToolCallEntry) {
        final run = <TranscriptEntry>[entry];
        var j = i + 1;
        while (j < entries.length &&
            (entries[j] is ThoughtEntry || entries[j] is ToolCallEntry)) {
          run.add(entries[j]);
          j++;
        }
        if (run.length >= 2) {
          segments.add(_TraceClusterSegment(List<TranscriptEntry>.unmodifiable(run)));
        } else {
          segments.add(_SingleBranchEntrySegment(entry));
        }
        i = j;
      } else {
        segments.add(_SingleBranchEntrySegment(entry));
        i++;
      }
    }
    return segments;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final visibleEntries = showChainOfThought
        ? entries
        : entries.where((e) => e is! ThoughtEntry).toList(growable: false);
    final segments = _segmentEntries(visibleEntries);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final seg in segments)
          switch (seg) {
            final _TraceClusterSegment cluster => _SideBranchTraceCluster(
              key: ValueKey<String>(
                '$keyPrefix-trace-group-${cluster.entries.first.id}',
              ),
              entries: cluster.entries,
              itemBuilder: (ctx, e) => _buildTraceEntry(ctx, e),
            ),
            final _SingleBranchEntrySegment single => _buildEntry(
              context,
              colors,
              single.entry,
            ),
          },
      ],
    );
  }

  Widget _buildTraceEntry(BuildContext context, TranscriptEntry entry) {
    if (entry is ThoughtEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: PolyglotThoughtRow(
          key: ValueKey<String>('$keyPrefix-thought-${entry.id}'),
          toggleKey: ValueKey<String>('$keyPrefix-thought-toggle-${entry.id}'),
          entry: entry,
          compact: true,
          workspacePath: workspacePath,
          onOpenFileLink: onOpenFileLink,
          onOpenImage: onOpenImage,
          remoteFileLoader: remoteFileLoader,
          initialExpanded: expandedThoughtIds.contains(entry.id),
          onExpandedChanged: (expanded) {
            if (expanded) {
              expandedThoughtIds.add(entry.id);
            } else {
              expandedThoughtIds.remove(entry.id);
            }
            onThoughtExpandedChanged?.call(entry.id, expanded);
          },
        ),
      );
    }
    if (entry is ToolCallEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: ToolCallRow(
          key: ValueKey<String>('$keyPrefix-tool-${entry.id}'),
          entry: entry,
          workspacePath: workspacePath,
          workspacePathCatalog: workspacePathCatalog,
          initialExpanded: expandedToolIds.contains(entry.id),
          onExpandedChanged: (expanded) {
            if (expanded) {
              expandedToolIds.add(entry.id);
            } else {
              expandedToolIds.remove(entry.id);
            }
            onToolExpandedChanged?.call(entry.id, expanded);
          },
          onOpenDiffInReview: onOpenDiffInReview,
          onOpenTurnGraph: onOpenInTurnGraph != null
              ? (targetSessionId, targetBranchId) => onOpenInTurnGraph!(
                  targetSessionId,
                  targetBranchId ??
                      (targetSessionId == null ? branch.branchId : null),
                )
              : null,
          onOpenSessionPortal: onOpenSessionPortal,
          onPreviewFile: onOpenFileLink != null
              ? (path) => onOpenFileLink!(
                  FileLinkTarget(
                    path: DesktopWindow.resolveLocalPath(
                      path,
                      workspacePath: workspacePath,
                    ),
                  ),
                )
              : null,
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildEntry(
    BuildContext context,
    PolyglotColors colors,
    TranscriptEntry entry,
  ) {
    if (entry is ThoughtEntry || entry is ToolCallEntry) {
      return _buildTraceEntry(context, entry);
    }

    if (entry is UserPromptEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 7),
        child: Container(
          decoration: BoxDecoration(
            color: colors.bgUserCard,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.65),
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
                child: ColoredBox(
                  color: colors.accentPrimary.withValues(alpha: 0.72),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(11, 7, 10, 7),
                child: PolyglotMarkdownView(
                  data: entry.text,
                  workspacePath: workspacePath,
                  onOpenFileLink: onOpenFileLink,
                  onOpenImage: onOpenImage,
                  remoteFileLoader: remoteFileLoader,
                  baseTextStyle: PolyglotTypography.body(
                    colors.textPrimary,
                    size: 12.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (entry is AssistantMessageEntry) {
      final text = entry.text;
      if (text.isEmpty && entry.isStreaming) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            '…',
            style: PolyglotTypography.body(colors.textMuted, size: 13),
          ),
        );
      }
      final cleanText = GoalPromptFormat.stripHtmlComments(text).trim();
      final hasMetrics =
          entry.turnUsage != null ||
          (entry.turnDurationMs != null && entry.turnDurationMs! > 0) ||
          (entry.modelLabel != null && entry.modelLabel!.trim().isNotEmpty);
      final showFooter =
          !entry.isStreaming && (cleanText.isNotEmpty || hasMetrics);

      return Padding(
        padding: const EdgeInsets.only(bottom: 7),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            PolyglotMarkdownView(
              key: ValueKey<String>('$keyPrefix-md-${entry.id}'),
              data: text,
              isStreaming: entry.isStreaming,
              workspacePath: workspacePath,
              onOpenFileLink: onOpenFileLink,
              onOpenImage: onOpenImage,
              onQuoteSelection: onQuoteText != null
                  ? (q) => onQuoteText!(entry, q)
                  : null,
              remoteFileLoader: remoteFileLoader,
              baseTextStyle: PolyglotTypography.body(
                colors.textPrimary,
                size: 13,
              ),
            ),
            if (showFooter)
              TurnStatsFooter(
                key: ValueKey<String>('$keyPrefix-stats-${entry.id}'),
                usage: entry.turnUsage,
                durationMs: entry.turnDurationMs,
                modelLabel: entry.modelLabel,
                compact: true,
                hasCopyableText: cleanText.isNotEmpty,
                buildCopyText: () => cleanText,
                onQuoteTurn: (onQuoteText != null && cleanText.isNotEmpty)
                    ? () => onQuoteText!(entry, cleanText)
                    : null,
              ),
          ],
        ),
      );
    }

    if (entry is LocalShellEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: colors.bgCanvas,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.5),
            ),
          ),
          child: Text(
            '\$ ${entry.command}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.mono(colors.textSecondary, size: 11),
          ),
        ),
      );
    }

    if (entry is ChildCompletionEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: ChildCompletionCapsule(
          key: ValueKey<String>('$keyPrefix-child-${entry.id}'),
          entry: entry,
          resolvedNodeName: resolveNodeName?.call(entry.sourceNodeId),
          onOpenSessionPortal: onOpenSessionPortal,
        ),
      );
    }

    final handoffText = entry is ProviderHandoffEntry
        ? '→ ${entry.toAgentName}'
        : agentNameResolver(branch.agentProfileId);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        handoffText,
        style: PolyglotTypography.monoBadge(colors.textMuted, size: 10),
      ),
    );
  }
}

final class _SideBranchTraceCluster extends StatefulWidget {
  const _SideBranchTraceCluster({
    super.key,
    required this.entries,
    required this.itemBuilder,
    this.initialExpanded = true,
  });

  final List<TranscriptEntry> entries;
  final Widget Function(BuildContext context, TranscriptEntry entry) itemBuilder;
  final bool initialExpanded;

  @override
  State<_SideBranchTraceCluster> createState() => _SideBranchTraceClusterState();
}

final class _SideBranchTraceClusterState
    extends State<_SideBranchTraceCluster> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initialExpanded;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isZh = Localizations.maybeLocaleOf(context)?.languageCode == 'zh';
    var thoughtCount = 0;
    var toolCount = 0;
    var running = false;
    for (final e in widget.entries) {
      if (e is ThoughtEntry) {
        thoughtCount++;
        if (!e.isCompleted) running = true;
      } else if (e is ToolCallEntry) {
        toolCount++;
        if (e.status == ToolCallStatus.pending ||
            e.status == ToolCallStatus.inProgress) {
          running = true;
        }
      }
    }

    final parts = <String>[
      if (thoughtCount > 0)
        isZh
            ? '$thoughtCount 段思考'
            : (thoughtCount == 1 ? '1 thought' : '$thoughtCount thoughts'),
      if (toolCount > 0)
        isZh
            ? '$toolCount 次工具'
            : (toolCount == 1 ? '1 tool' : '$toolCount tools'),
    ];
    final summary = parts.join(' · ');

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Container(
        decoration: BoxDecoration(
          color: colors.bgCanvas.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: colors.borderSubtle.withValues(alpha: 0.55),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SelectionContainer.disabled(
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _expanded = !_expanded),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 5,
                    ),
                    child: Row(
                      children: [
                        if (running)
                          StatusDot(
                            color: colors.accentSecondary,
                            size: 6,
                            pulsing: true,
                          )
                        else
                          CelestialStarMark(
                            color: colors.accentSecondary,
                            size: 10.5,
                          ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.monoBadge(
                              colors.textSecondary,
                              size: 10,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ),
                        AnimatedRotation(
                          turns: _expanded ? 0.25 : 0.0,
                          duration: PolyglotMotion.fast(context),
                          curve: PolyglotMotion.easeOut,
                          child: Icon(
                            PolyglotIcons.chevronRight,
                            size: 13,
                            color: colors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            AnimatedSize(
              duration: PolyglotMotion.normal(context),
              curve: PolyglotMotion.easeOut,
              alignment: Alignment.topCenter,
              child: _expanded
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(9, 2, 9, 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final e in widget.entries)
                            widget.itemBuilder(context, e),
                        ],
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }
}

/// Renders an immutable [AssistantMessageEntry.landedTrace] snapshot
/// (`ThoughtEntry` + `ToolCallEntry`) on mainline using the exact same
/// Aerospace trace cluster, [PolyglotThoughtRow], and [ToolCallRow] primitives
/// as [SideBranchEntriesView] (ADR 0003 §2.3).
final class LandedTraceView extends StatelessWidget {
  const LandedTraceView({
    super.key,
    required this.entries,
    required this.workspacePath,
    this.workspacePathCatalog = WorkspacePathCatalog.empty,
    required this.expandedThoughtIds,
    required this.expandedToolIds,
    required this.keyPrefix,
    this.sourceBranchId,
    this.initialExpanded = false,
    this.showChainOfThought = true,
    this.onThoughtExpandedChanged,
    this.onToolExpandedChanged,
    this.onOpenInTurnGraph,
    this.onOpenSessionPortal,
    this.resolveNodeName,
    this.onOpenFileLink,
    this.onOpenImage,
    this.onOpenDiffInReview,
    this.remoteFileLoader,
    this.remoteCatalogForTrace,
  });

  final List<TranscriptEntry> entries;
  final String workspacePath;
  final WorkspacePathCatalog workspacePathCatalog;
  final Set<String> expandedThoughtIds;
  final Set<String> expandedToolIds;
  final String keyPrefix;
  final String? sourceBranchId;
  final bool initialExpanded;
  final bool showChainOfThought;
  final void Function(String entryId, bool expanded)? onThoughtExpandedChanged;
  final void Function(String entryId, bool expanded)? onToolExpandedChanged;
  final void Function(String? targetSessionId, String? targetBranchId)?
  onOpenInTurnGraph;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;
  final String? Function(String nodeId)? resolveNodeName;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final ValueChanged<String>? onOpenImage;
  final ValueChanged<String>? onOpenDiffInReview;
  final RemoteAssetPreviewLoader? remoteFileLoader;
  final RemoteCatalogEntryBinding? Function(String traceEntryId)?
  remoteCatalogForTrace;

  @override
  Widget build(BuildContext context) {
    final traceEntries = entries
        .where(
          (e) =>
              (showChainOfThought && e is ThoughtEntry) || e is ToolCallEntry,
        )
        .toList(growable: false);
    if (traceEntries.isEmpty) {
      return const SizedBox.shrink();
    }
    if (traceEntries.length >= 2) {
      return _SideBranchTraceCluster(
        key: ValueKey<String>('$keyPrefix-cluster-${traceEntries.first.id}'),
        entries: traceEntries,
        initialExpanded: initialExpanded,
        itemBuilder: _buildTraceEntry,
      );
    }
    return _buildTraceEntry(context, traceEntries.single);
  }

  Widget _buildTraceEntry(BuildContext context, TranscriptEntry entry) {
    if (entry is ThoughtEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: PolyglotThoughtRow(
          key: ValueKey<String>('$keyPrefix-thought-${entry.id}'),
          toggleKey: ValueKey<String>('$keyPrefix-thought-toggle-${entry.id}'),
          entry: entry,
          compact: true,
          workspacePath: workspacePath,
          onOpenFileLink: onOpenFileLink,
          onOpenImage: onOpenImage,
          remoteFileLoader: remoteFileLoader,
          remoteCatalog: remoteCatalogForTrace?.call(entry.id),
          initialExpanded: expandedThoughtIds.contains(entry.id),
          onExpandedChanged: (expanded) {
            if (expanded) {
              expandedThoughtIds.add(entry.id);
            } else {
              expandedThoughtIds.remove(entry.id);
            }
            onThoughtExpandedChanged?.call(entry.id, expanded);
          },
        ),
      );
    }
    if (entry is ToolCallEntry) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 5),
        child: ToolCallRow(
          key: ValueKey<String>('$keyPrefix-tool-${entry.id}'),
          entry: entry,
          workspacePath: workspacePath,
          workspacePathCatalog: workspacePathCatalog,
          remoteCatalog: remoteCatalogForTrace?.call(entry.id),
          initialExpanded: expandedToolIds.contains(entry.id),
          onExpandedChanged: (expanded) {
            if (expanded) {
              expandedToolIds.add(entry.id);
            } else {
              expandedToolIds.remove(entry.id);
            }
            onToolExpandedChanged?.call(entry.id, expanded);
          },
          onOpenDiffInReview: onOpenDiffInReview,
          onOpenTurnGraph: onOpenInTurnGraph != null
              ? (targetSessionId, targetBranchId) => onOpenInTurnGraph!(
                  targetSessionId,
                  targetBranchId ??
                      (targetSessionId == null ? sourceBranchId : null),
                )
              : null,
          onOpenSessionPortal: onOpenSessionPortal,
          onPreviewFile: onOpenFileLink != null
              ? (path) => onOpenFileLink!(
                  FileLinkTarget(
                    path: DesktopWindow.resolveLocalPath(
                      path,
                      workspacePath: workspacePath,
                    ),
                  ),
                )
              : null,
        ),
      );
    }
    return const SizedBox.shrink();
  }
}
