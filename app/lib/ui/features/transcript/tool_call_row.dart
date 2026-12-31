import 'dart:async';
import 'dart:convert';

import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart'
    show CompactedToolTarget, WorkspacePathCatalog, WorkspacePathCompactor;
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart';

import '../../../infra/desktop_window.dart';
import '../../../infra/safe_uri.dart';
import '../../../l10n/l10n.dart';
import '../../../session/transcript_models.dart';
import '../../design/provider_icon.dart';
import '../../design/web_chip_brand_icons.dart';
import '../../design/web_chip_presets.dart';
import '../review/diff_view.dart';
import 'web_chip_interactive_card.dart';
import 'widgets/remote_catalog_detail_widgets.dart';

/// Collapsible one-line tool summary row that expands into a calm, border-diet
/// thread-rail view (unified terminal surface, borderless inline diffs with
/// Catppuccin file icons, and zero redundant boilerplate output on file edits).
final class ToolCallRow extends StatefulWidget {
  const ToolCallRow({
    super.key,
    required this.entry,
    required this.workspacePath,
    this.workspacePathCatalog = WorkspacePathCatalog.empty,
    this.initialExpanded = false,
    this.onExpandedChanged,
    this.onOpenDiffInReview,
    this.onPreviewFile,
    this.onOpenTurnGraph,
    this.onOpenSessionPortal,
    this.remoteCatalog,
  });

  final ToolCallEntry entry;
  final String workspacePath;
  final WorkspacePathCatalog workspacePathCatalog;
  final bool initialExpanded;
  final ValueChanged<bool>? onExpandedChanged;
  final ValueChanged<String>? onOpenDiffInReview;
  final ValueChanged<String>? onPreviewFile;
  final void Function(String? targetSessionId, String? targetBranchId)?
  onOpenTurnGraph;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;
  final RemoteCatalogEntryBinding? remoteCatalog;

  @override
  State<ToolCallRow> createState() => _ToolCallRowState();
}

final class _ToolCallRowState extends State<ToolCallRow> {
  late bool _expanded;
  bool _copiedOutput = false;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initialExpanded;
  }

  @override
  void didUpdateWidget(covariant ToolCallRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.id != widget.entry.id ||
        oldWidget.initialExpanded != widget.initialExpanded) {
      _expanded = widget.initialExpanded;
    }
  }

  void _toggleExpanded() {
    final next = !_expanded;
    setState(() => _expanded = next);
    widget.onExpandedChanged?.call(next);
  }

  Future<void> _copyOutput(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _copiedOutput = true);
    await Future<void>.delayed(const Duration(milliseconds: 1400));
    if (mounted) setState(() => _copiedOutput = false);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final entry = widget.entry;
    final remoteMeta = widget.remoteCatalog?.meta;
    final branchDetails = _BranchToolCallDetails.extract(entry);
    final polyglotPresentation = PolyglotToolPresenter.present(
      title: entry.title,
      kind: entry.kind,
      toolName: remoteMeta?.toolName,
      portal: remoteMeta?.portal,
      rawInput: entry.rawInput,
      rawOutput: entry.rawOutput,
      outputText: entry.outputText,
      hasLocations: entry.locations.isNotEmpty,
      hasDiffs: entry.diffs.isNotEmpty,
      hasCommand: entry.commandPreview != null,
      isFailed: entry.status == ToolCallStatus.failed,
    );
    final isSemanticError =
        entry.status == ToolCallStatus.failed ||
        (polyglotPresentation?.isError ?? false);
    final statusColor = switch (entry.status) {
      ToolCallStatus.completed =>
        isSemanticError ? colors.statusDanger : colors.statusOk,
      ToolCallStatus.failed => colors.statusDanger,
      ToolCallStatus.pending ||
      ToolCallStatus.inProgress => colors.accentPrimary,
    };
    final scheduleDetails =
        branchDetails == null && polyglotPresentation == null
        ? _ScheduleCallDetails.extract(entry)
        : null;
    final schedulePill = scheduleDetails?.headerPill(l10n);
    final usePolyglotBadge =
        branchDetails == null &&
        scheduleDetails == null &&
        polyglotPresentation != null;
    final kindTag =
        branchDetails?.badgeLabel(l10n) ??
        scheduleDetails?.badgeLabel(l10n) ??
        _kindLabel(entry, l10n);
    final (added, removed) = entry.diffs.isNotEmpty
        ? entry.diffDelta
        : (remoteMeta?.catalogDiffDelta ?? (0, 0));
    final searchDetails =
        branchDetails == null && scheduleDetails == null && !usePolyglotBadge
        ? _SearchCallDetails.extract(entry, l10n)
        : null;
    final expandable =
        entry.diffs.isNotEmpty ||
        entry.locations.isNotEmpty ||
        entry.commandPreview != null ||
        entry.outputText != null ||
        branchDetails != null ||
        polyglotPresentation != null ||
        searchDetails != null ||
        scheduleDetails != null ||
        entry.rawInput != null ||
        (remoteMeta?.hasAnyDetails ?? false) ||
        (remoteMeta?.isDetailLoading ?? false) ||
        remoteMeta?.detailError != null ||
        (remoteMeta?.isDetailIncomplete ?? false);
    final primaryFilePath = entry.diffs.isNotEmpty
        ? entry.diffs.first.path
        : (entry.locations.isNotEmpty ? entry.locations.first.path : null);
    final compactedTarget = _resolveCompactedTarget(
      entry,
      workspacePath: widget.workspacePath,
      workspacePathCatalog: widget.workspacePathCatalog,
      branchDetails: branchDetails,
      polyglotPresentation: polyglotPresentation,
      scheduleDetails: scheduleDetails,
    );
    final headerTitle =
        compactedTarget?.displayText ??
        _resolveHeaderTitle(
          entry,
          l10n: l10n,
          workspacePath: widget.workspacePath,
          branchDetails: branchDetails,
          polyglotPresentation: polyglotPresentation,
          searchDetails: searchDetails,
          scheduleDetails: scheduleDetails,
        );
    final scopeLabel = compactedTarget?.scopeLabel?.trim();
    final hasScopeLabel = scopeLabel != null && scopeLabel.isNotEmpty;
    final headerTextStyle = PolyglotTypography.mono(
      isSemanticError ? colors.statusDanger : colors.textSecondary,
      size: 11.5,
      height: 1.35,
    );
    final headerTooltip =
        (compactedTarget != null &&
            compactedTarget.isCompacted &&
            compactedTarget.fullText != null &&
            compactedTarget.fullText!.isNotEmpty)
        ? compactedTarget.fullText!
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SelectionContainer.disabled(
          child: MouseRegion(
            cursor: expandable
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: expandable ? _toggleExpanded : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2.5),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final maxRowWidth = constraints.maxWidth;
                    final scopeChipMaxWidth = maxRowWidth.isFinite
                        ? (maxRowWidth * 0.24).clamp(48.0, 132.0)
                        : 132.0;
                    final portalMaxWidth = maxRowWidth.isFinite
                        ? (maxRowWidth - 210.0).clamp(0.0, 190.0)
                        : 190.0;
                    final showInlinePortal =
                        polyglotPresentation != null &&
                        polyglotPresentation.hasNavigablePortal &&
                        widget.onOpenSessionPortal != null &&
                        portalMaxWidth >= 70.0;
                    return Row(
                      children: [
                  SizedBox(
                    width: 12,
                    child: Center(
                      child: StatusDot(
                        color: statusColor,
                        size: 6,
                        pulsing:
                            entry.status == ToolCallStatus.inProgress ||
                            entry.status == ToolCallStatus.pending,
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  if (usePolyglotBadge) ...[
                    PolyglotToolBadge(presentation: polyglotPresentation),
                    const SizedBox(width: 7),
                  ] else if (kindTag != null) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: (branchDetails != null || scheduleDetails != null)
                            ? colors.accentPrimary.withValues(
                                alpha: isDark ? 0.16 : 0.12,
                              )
                            : entry.isEditKind
                            ? colors.accentSecondary.withValues(
                                alpha: isDark ? 0.14 : 0.13,
                              )
                            : colors.bgSubtle,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (branchDetails != null) ...[
                            ForkBranchGlyph(
                              color: colors.accentPrimary,
                              size: 11,
                            ),
                            const SizedBox(width: 3.5),
                          ] else if (scheduleDetails != null) ...[
                            Icon(
                              scheduleDetails.isCron
                                  ? Icons.update_rounded
                                  : Icons.timer_outlined,
                              size: 11,
                              color: colors.accentPrimary,
                            ),
                            const SizedBox(width: 3.5),
                          ],
                          Text(
                            kindTag,
                            style: PolyglotTypography.monoBadge(
                              (branchDetails != null || scheduleDetails != null)
                                  ? colors.accentPrimary
                                  : entry.isEditKind
                                  ? colors.accentSecondary
                                  : colors.textMuted,
                              size: 9.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 7),
                  ],
                  if (primaryFilePath != null && entry.isEditKind) ...[
                    PolyglotFileIcon(filePath: primaryFilePath, size: 13.5),
                    const SizedBox(width: 6),
                  ],
                  if (hasScopeLabel) ...[
                    _WorkspaceScopeChip(
                      key: ValueKey<String>('tool-row-scope-${entry.id}'),
                      label: scopeLabel,
                      isWorktreeScope: compactedTarget?.isWorktreeScope ?? false,
                      maxWidth: scopeChipMaxWidth,
                      isDark: isDark,
                      colors: colors,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: _buildHeaderTitleText(
                      headerTitle: headerTitle,
                      style: headerTextStyle,
                      useMiddleEllipsis: compactedTarget?.isPath ?? false,
                      tooltip: headerTooltip,
                    ),
                  ),
                  if (schedulePill != null) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgSubtle,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        schedulePill,
                        style: PolyglotTypography.monoBadge(
                          colors.textMuted,
                          size: 9.5,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                  if (searchDetails != null &&
                      searchDetails.sources.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Text(
                      searchDetails.sources.length == 1
                          ? l10n.toolSourceCountOne(
                              searchDetails.sources.length,
                            )
                          : l10n.toolSourceCountMany(
                              searchDetails.sources.length,
                            ),
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 10,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                  if (added > 0 || removed > 0) ...[
                    const SizedBox(width: 8),
                    if (added > 0)
                      Text(
                        '+$added',
                        style: PolyglotTypography.monoBadge(
                          colors.statusOk,
                          size: 10.5,
                        ),
                      ),
                    if (added > 0 && removed > 0) const SizedBox(width: 4),
                    if (removed > 0)
                      Text(
                        '-$removed',
                        style: PolyglotTypography.monoBadge(
                          colors.statusDanger,
                          size: 10.5,
                        ),
                      ),
                  ],
                  if (showInlinePortal) ...[
                    const SizedBox(width: 8),
                    PolyglotToolPortalChip(
                      key: ValueKey<String>('tool-row-portal-${entry.id}'),
                      presentation: polyglotPresentation,
                      onOpenPortal: widget.onOpenSessionPortal,
                      compact: true,
                      maxWidth: portalMaxWidth,
                      labelOverride:
                          branchDetails != null &&
                              (polyglotPresentation.portalTarget?.hasBranch ??
                                  false)
                          ? l10n.branchToolOpenGraphAction
                          : null,
                    ),
                  ],
                  if (primaryFilePath != null &&
                      widget.onPreviewFile != null) ...[
                    const SizedBox(width: 8),
                    PolyglotChip(
                      onTap: () => widget.onPreviewFile!(primaryFilePath),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      borderRadius: 5,
                      backgroundColor: colors.bgAccentSubtle,
                      child: Text(
                        l10n.commonPreview,
                        style: PolyglotTypography.uiLabel(
                          colors.accentPrimary,
                          size: 10.5,
                        ),
                      ),
                    ),
                  ],
                  if (_expanded &&
                      entry.diffs.isNotEmpty &&
                      widget.onOpenDiffInReview != null) ...[
                    const SizedBox(width: 8),
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => widget.onOpenDiffInReview!(
                          entry.toolCallId,
                        ),
                        child: Text(
                          l10n.toolReviewAction,
                          style: PolyglotTypography.uiLabel(
                            colors.accentPrimary,
                            size: 11,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (expandable) ...[
                    const SizedBox(width: 5),
                    AnimatedRotation(
                      turns: _expanded ? 0.25 : 0.0,
                      duration: PolyglotMotion.fast(context),
                      curve: PolyglotMotion.easeOut,
                      child: Icon(
                        PolyglotIcons.chevronRight,
                        size: 14,
                        color: colors.textMuted,
                      ),
                    ),
                  ],
                    ],
                  );
                },
              ),
            ),
          ),
        ),
        ),
        if (expandable)
          AnimatedSize(
            duration: PolyglotMotion.normal(context),
            curve: PolyglotMotion.easeOut,
            alignment: Alignment.topLeft,
            child: _expanded
                ? Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(top: 6, left: 5.25),
                    padding: const EdgeInsets.only(left: 14, top: 2, bottom: 4),
                    decoration: BoxDecoration(
                      border: Border(
                        left: BorderSide(
                          color: colors.borderStrong.withValues(alpha: 0.55),
                          width: 1.5,
                        ),
                      ),
                    ),
                    child: _buildExpandedBody(
                      context,
                      colors,
                      entry,
                      branchDetails: branchDetails,
                      polyglotPresentation: polyglotPresentation,
                      searchDetails: searchDetails,
                      scheduleDetails: scheduleDetails,
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
      ],
    );
  }

  Widget _buildExpandedBody(
    BuildContext context,
    PolyglotColors colors,
    ToolCallEntry entry, {
    _BranchToolCallDetails? branchDetails,
    PolyglotToolPresentation? polyglotPresentation,
    _SearchCallDetails? searchDetails,
    _ScheduleCallDetails? scheduleDetails,
  }) {
    final l10n = context.l10n;
    final blocks = <Widget>[];
    final command = entry.commandPreview;
    final output = entry.outputText;
    final hasOutput = output != null && output.trim().isNotEmpty;

    // 00. Structured ADR 0007 branch MCP tool summary
    if (branchDetails != null) {
      blocks.add(_buildBranchDetailsCard(colors, l10n, branchDetails));
    } else if (polyglotPresentation != null) {
      blocks.add(
        PolyglotToolSummaryCard(
          presentation: polyglotPresentation,
          onOpenPortal: widget.onOpenSessionPortal,
        ),
      );
    }

    // 0. Structured schedule (Antigravity timer / cron wakeup) summary
    if (scheduleDetails != null) {
      blocks.add(_buildScheduleDetailsCard(colors, l10n, scheduleDetails));
    }

    // 0b. Structured search/fetch summary (Grok XSearch/WebSearch, Codex, Agy)
    if (searchDetails != null) {
      blocks.add(_buildSearchDetailsCard(colors, l10n, searchDetails));
    }

    // 1. File locations not already displayed in a diff
    if (entry.locations.isNotEmpty) {
      final diffPathsLower = <String>{
        for (final d in entry.diffs) normalizeAcpPath(d.path).toLowerCase(),
      };
      final uniquePaths = <String>{
        for (final loc in entry.locations)
          if (!diffPathsLower.contains(normalizeAcpPath(loc.path).toLowerCase()))
            normalizeAcpPath(loc.path),
      };
      if (uniquePaths.isNotEmpty) {
        blocks.add(
          LayoutBuilder(
            builder: (context, constraints) {
              final maxChipTextWidth = constraints.maxWidth.isFinite
                  ? (constraints.maxWidth - 56).clamp(80.0, 360.0)
                  : 360.0;
              return Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final path in uniquePaths)
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () {
                          if (widget.onPreviewFile != null) {
                            widget.onPreviewFile!(path);
                          } else {
                            DesktopWindow.openInDefaultApp(
                              path,
                              workspacePath: widget.workspacePath,
                            );
                          }
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: colors.bgSubtle,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              PolyglotFileIcon(filePath: path, size: 12.5),
                              const SizedBox(width: 6),
                              Flexible(
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: maxChipTextWidth,
                                  ),
                                  child: Text(
                                    WorkspacePathCompactor.compactFilePath(
                                      path,
                                      sessionWorkspacePath:
                                          widget.workspacePath,
                                      catalog: widget.workspacePathCatalog,
                                    ).plainSummary,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: PolyglotTypography.monoBadge(
                                      colors.textSecondary,
                                      size: 10.5,
                                      weight: FontWeight.w400,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 5),
                              Icon(
                                PolyglotIcons.openInNew,
                                size: 11,
                                color: colors.textMuted,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        );
      }
    }

    // 2. Unified borderless terminal surface (command + ANSI output together!)
    final inUnifiedSelection = TranscriptSelectionScope.isInsideUnifiedArea(
      context,
    );
    if (command != null) {
      blocks.add(
        Container(
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(9),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1.5),
                      child: Icon(
                        PolyglotIcons.terminal,
                        size: 13,
                        color: colors.accentPrimary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: inUnifiedSelection
                          ? Text(
                              '\$ $command',
                              style: PolyglotTypography.mono(
                                colors.textPrimary,
                                size: 11.5,
                                height: 1.35,
                              ),
                            )
                          : SelectableText(
                              '\$ $command',
                              style: PolyglotTypography.mono(
                                colors.textPrimary,
                                size: 11.5,
                                height: 1.35,
                              ),
                            ),
                    ),
                    if (hasOutput)
                      SelectionContainer.disabled(
                        child: PolyglotIconButton(
                          icon: _copiedOutput
                              ? PolyglotIcons.check
                              : PolyglotIcons.copy,
                          tooltip: _copiedOutput
                              ? l10n.commonCopied
                              : l10n.toolCopyOutputTooltip,
                          size: 12,
                          padding: const EdgeInsets.all(4),
                          color: _copiedOutput ? colors.statusOk : null,
                          onPressed: () => _copyOutput(output),
                        ),
                      ),
                  ],
                ),
              ),
              if (hasOutput) ...[
                Divider(
                  height: 1,
                  thickness: 1,
                  color: colors.borderSubtle.withValues(alpha: 0.35),
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
                    child: AnsiText(
                      data: output,
                      fontSize: 11.5,
                      selectable: !inUnifiedSelection,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    // 3. Quiet borderless inline diffs (multi-file edits keep file headers)
    final multiDiff = entry.diffs.length > 1;
    for (final diff in entry.diffs) {
      blocks.add(
        PolyglotDiffView(
          displayPath: WorkspacePathCompactor.compactFilePath(
            diff.path,
            sessionWorkspacePath: widget.workspacePath,
            catalog: widget.workspacePathCatalog,
          ).plainSummary,
          oldText: diff.oldText,
          newText: diff.newText,
          maxLines: 12,
          showHeader: multiDiff,
          borderless: true,
          backgroundColor: colors.bgSubtle,
          onViewFullDiff: widget.onOpenDiffInReview != null
              ? () => widget.onOpenDiffInReview!(entry.toolCallId)
              : null,
        ),
      );
    }

    // 4. Standalone output ONLY when not already shown inside the unified
    //    terminal surface AND NOT redundant boilerplate on a successful file
    //    edit or quiet UI control cue.
    final isSemanticError =
        entry.status == ToolCallStatus.failed ||
        (polyglotPresentation?.isError ?? false);
    final suppressRedundantOutput =
        (entry.diffs.isNotEmpty ||
            (polyglotPresentation?.category == PolyglotToolCategory.uiControl &&
                !polyglotPresentation!.isError)) &&
        entry.status != ToolCallStatus.failed;
    if (command == null && hasOutput && !suppressRedundantOutput) {
      blocks.add(
        Container(
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(9),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 5, 6, 5),
                child: Row(
                  children: [
                    Text(
                      isSemanticError
                          ? l10n.toolErrorOutputBadge
                          : l10n.toolOutputBadge,
                      style: PolyglotTypography.monoBadge(
                        isSemanticError
                            ? colors.statusDanger
                            : colors.textMuted,
                        size: 9.5,
                      ),
                    ),
                    const Spacer(),
                    PolyglotIconButton(
                      icon: _copiedOutput
                          ? PolyglotIcons.check
                          : PolyglotIcons.copy,
                      tooltip: _copiedOutput
                          ? l10n.commonCopied
                          : l10n.toolCopyOutputTooltip,
                      size: 12,
                      padding: const EdgeInsets.all(3),
                      color: _copiedOutput ? colors.statusOk : null,
                      onPressed: () => _copyOutput(output),
                    ),
                  ],
                ),
              ),
              Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle.withValues(alpha: 0.35),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(10),
                  child: AnsiText(
                    data: output,
                    fontSize: 11.5,
                    selectable: !inUnifiedSelection,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // 5. Structured input fallback when no richer block exists yet
    if (blocks.isEmpty && entry.rawInput != null) {
      final formatted = _formatRawInput(entry.rawInput!);
      blocks.add(
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(9),
          ),
          child: inUnifiedSelection
              ? Text(
                  formatted,
                  style: PolyglotTypography.mono(
                    colors.textSecondary,
                    size: 11,
                    height: 1.4,
                  ),
                )
              : SelectableText(
                  formatted,
                  style: PolyglotTypography.mono(
                    colors.textSecondary,
                    size: 11,
                    height: 1.4,
                  ),
                ),
        ),
      );
    }

    appendRemoteCatalogToolBlocks(blocks, widget.remoteCatalog);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < blocks.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          blocks[i],
        ],
      ],
    );
  }

  Widget _buildBranchDetailsCard(
    PolyglotColors colors,
    AppLocalizations l10n,
    _BranchToolCallDetails details,
  ) {
    final policyLabel = switch (details.returnPolicy?.normalizedUiMode) {
      BranchReturnPolicy.direct => l10n.branchModeDirect,
      BranchReturnPolicy.manual ||
      BranchReturnPolicy.agentDecided => l10n.branchModeSideBranches,
      null => null,
    };
    final inUnified = TranscriptSelectionScope.isInsideUnifiedArea(context);
    final detailBody = details.summary ?? details.prompt;
    final detailHeading = details.summary != null
        ? l10n.branchToolSummaryLabel
        : l10n.branchToolPromptLabel;
    final jumpBranchId = details.readBranchId ?? details.branchId;

    return Container(
      key: ValueKey<String>('branch-tool-card-${details.kind.name}'),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(9),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                ForkBranchGlyph(color: colors.accentPrimary, size: 13.5),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    details.title(l10n),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                if (widget.onOpenTurnGraph != null) ...[
                  const SizedBox(width: 8),
                  SelectionContainer.disabled(
                    child: PolyglotChip(
                      key: const ValueKey<String>('branch-tool-open-graph'),
                      onTap: () => widget.onOpenTurnGraph!(
                        details.sessionId,
                        jumpBranchId,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      borderRadius: 6,
                      backgroundColor: colors.bgAccentSubtle,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            l10n.branchToolOpenGraphAction,
                            style: PolyglotTypography.uiLabel(
                              colors.accentPrimary,
                              size: 10.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.north_east_rounded,
                            size: 11,
                            color: colors.accentPrimary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (details.targets.isNotEmpty ||
              policyLabel != null ||
              details.sessionId != null ||
              details.branchId != null ||
              details.readBranchId != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 9),
              child: Wrap(
                spacing: 6,
                runSpacing: 5,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final target in details.targets)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgElevated,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(
                          color: colors.borderSubtle.withValues(alpha: 0.7),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ProviderIcon.forAgentId(
                            target,
                            size: 11.5,
                            branded: true,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            target,
                            style: PolyglotTypography.monoBadge(
                              colors.textPrimary,
                              size: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (policyLabel != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgAccentSubtle,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        '${l10n.branchToolReturnPolicyLabel}: $policyLabel',
                        style: PolyglotTypography.monoBadge(
                          colors.accentPrimary,
                          size: 10,
                        ),
                      ),
                    ),
                  if (details.readBranchId != null)
                    Container(
                      key: const ValueKey<String>(
                        'branch-tool-peek-target-chip',
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgAccentSubtle,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        l10n.branchToolPeekTargetLabel(details.readBranchId!),
                        style: PolyglotTypography.monoBadge(
                          colors.accentPrimary,
                          size: 10,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                  if (details.sessionId != null)
                    Container(
                      key: const ValueKey<String>(
                        'branch-tool-peek-session-chip',
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgElevated,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(
                          color: colors.borderSubtle.withValues(alpha: 0.7),
                        ),
                      ),
                      child: Text(
                        '${l10n.branchToolPeekSessionLabel}: ${details.sessionId}',
                        style: PolyglotTypography.monoBadge(
                          colors.textSecondary,
                          size: 10,
                        ),
                      ),
                    ),
                  if (details.branchId != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgElevated,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(
                          color: colors.borderSubtle.withValues(alpha: 0.7),
                        ),
                      ),
                      child: Text(
                        '${l10n.branchToolBranchIdLabel}: ${details.branchId}',
                        style: PolyglotTypography.monoBadge(
                          colors.textSecondary,
                          size: 10,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (detailBody != null && detailBody.isNotEmpty) ...[
            Divider(
              height: 1,
              thickness: 1,
              color: colors.borderSubtle.withValues(alpha: 0.35),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    detailHeading.toUpperCase(),
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 9.5,
                    ),
                  ),
                  const SizedBox(height: 5),
                  if (inUnified)
                    Text(
                      detailBody,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 12,
                        weight: FontWeight.w400,
                      ).copyWith(height: 1.45),
                    )
                  else
                    SelectableText(
                      detailBody,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 12,
                        weight: FontWeight.w400,
                      ).copyWith(height: 1.45),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildScheduleDetailsCard(
    PolyglotColors colors,
    AppLocalizations l10n,
    _ScheduleCallDetails details,
  ) {
    final timingLabel = details.timingLabel(l10n);
    final metaChips = details.metaChips(l10n);
    final copyText = details.prompt ?? timingLabel;
    return Container(
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(9),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  details.isCron ? Icons.update_rounded : Icons.timer_outlined,
                  size: 14,
                  color: colors.accentPrimary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    details.isCron
                        ? l10n.toolScheduleRecurringCron(timingLabel)
                        : l10n.toolScheduleOneShotTimer(timingLabel),
                    style: PolyglotTypography.mono(
                      colors.textPrimary,
                      size: 11.5,
                      weight: FontWeight.w500,
                      height: 1.35,
                    ),
                  ),
                ),
                if (copyText.isNotEmpty)
                  SelectionContainer.disabled(
                    child: PolyglotIconButton(
                      icon: _copiedOutput
                          ? PolyglotIcons.check
                          : PolyglotIcons.copy,
                      tooltip: _copiedOutput
                          ? l10n.commonCopied
                          : l10n.toolCopyWakeupPromptTooltip,
                      size: 12,
                      padding: const EdgeInsets.all(4),
                      color: _copiedOutput ? colors.statusOk : null,
                      onPressed: () => _copyOutput(copyText),
                    ),
                  ),
              ],
            ),
          ),
          if (metaChips.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 9),
              child: Wrap(
                spacing: 6,
                runSpacing: 5,
                children: [
                  for (final chip in metaChips)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgElevated,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(
                          color: colors.borderSubtle.withValues(alpha: 0.7),
                        ),
                      ),
                      child: Text(
                        chip,
                        style: PolyglotTypography.monoBadge(
                          colors.textMuted,
                          size: 10,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (details.prompt != null && details.prompt!.isNotEmpty) ...[
            Divider(
              height: 1,
              thickness: 1,
              color: colors.borderSubtle.withValues(alpha: 0.35),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.toolWakeupPromptBadge,
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 9.5,
                    ),
                  ),
                  const SizedBox(height: 5),
                  if (TranscriptSelectionScope.isInsideUnifiedArea(context))
                    Text(
                      details.prompt!,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 12,
                        weight: FontWeight.w400,
                      ).copyWith(height: 1.45),
                    )
                  else
                    SelectableText(
                      details.prompt!,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 12,
                        weight: FontWeight.w400,
                      ).copyWith(height: 1.45),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSearchDetailsCard(
    PolyglotColors colors,
    AppLocalizations l10n,
    _SearchCallDetails details,
  ) {
    final copyText = details.query ?? details.targetUrl;
    final chipRegistry = WebChipRegistryScope.of(context);
    final targetDescriptor = details.query == null && details.targetUrl != null
        ? chipRegistry.resolveUrl(details.targetUrl!)
        : null;
    return Container(
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(9),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1.5),
                  child: details.query == null && details.targetUrl != null
                      ? WebChipIcon(
                          urlOrHost:
                              targetDescriptor?.faviconHostForBrightness(
                                isDark: context.isDark,
                              ) ??
                              details.targetUrl!,
                          brandIconId: targetDescriptor?.brandIconId,
                          customIconSvg:
                              targetDescriptor?.customIconSvgForBrightness(
                                isDark: context.isDark,
                              ),
                          preserveCustomIconColors:
                              targetDescriptor
                                  ?.preserveCustomIconColorsForBrightness(
                                    isDark: context.isDark,
                                  ) ??
                              false,
                          size: 13,
                          iconPreference: chipRegistry.iconPreference,
                          fallbackIcon: PolyglotIcons.search,
                          fallbackColor: colors.accentPrimary,
                        )
                      : Icon(
                          PolyglotIcons.search,
                          size: 13,
                          color: colors.accentPrimary,
                        ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    details.query ??
                        details.targetUrl ??
                        l10n.toolSearchTitleFallback,
                    style: PolyglotTypography.mono(
                      colors.textPrimary,
                      size: 11.5,
                      height: 1.4,
                    ),
                  ),
                ),
                if (copyText != null && copyText.isNotEmpty)
                  SelectionContainer.disabled(
                    child: PolyglotIconButton(
                      icon: _copiedOutput
                          ? PolyglotIcons.check
                          : PolyglotIcons.copy,
                      tooltip: _copiedOutput
                          ? l10n.commonCopied
                          : l10n.toolCopyQueryTooltip,
                      size: 12,
                      padding: const EdgeInsets.all(4),
                      color: _copiedOutput ? colors.statusOk : null,
                      onPressed: () => _copyOutput(copyText),
                    ),
                  ),
              ],
            ),
          ),
          if (details.metaChips.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 9),
              child: Wrap(
                spacing: 6,
                runSpacing: 5,
                children: [
                  for (final chip in details.metaChips)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgElevated,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(
                          color: colors.borderSubtle.withValues(alpha: 0.7),
                        ),
                      ),
                      child: Text(
                        chip,
                        style: PolyglotTypography.monoBadge(
                          colors.textMuted,
                          size: 10,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (details.sources.isNotEmpty) ...[
            Divider(
              height: 1,
              thickness: 1,
              color: colors.borderSubtle.withValues(alpha: 0.35),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 7, 12, 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.toolSourcesHeading(details.sources.length),
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 9.5,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final url in details.sources) ...[
                        Builder(
                          builder: (chipCtx) {
                            final descriptor = chipRegistry.resolveUrl(url);
                            final sourceLabel =
                                descriptor?.label ?? _shortSourceLabel(url);
                            final tooltipText =
                                descriptor?.tooltipSubtitle != null
                                ? '${descriptor!.tooltipSubtitle}\n$url'
                                : url;
                            return SelectionContainer.disabled(
                              child: Tooltip(
                                message: tooltipText,
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  opaque: true,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => handleWebsiteChipTap(
                                      chipCtx,
                                      url: url,
                                      descriptor: descriptor,
                                      iconPreference:
                                          chipRegistry.iconPreference,
                                    ),
                                    child: Container(
                                      constraints: const BoxConstraints(
                                        maxWidth: 310,
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 4,
                                      ),
                                      decoration: BoxDecoration(
                                        color: colors.bgElevated,
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color: colors.borderSubtle.withValues(
                                            alpha: 0.75,
                                          ),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          WebChipIcon(
                                            urlOrHost:
                                                descriptor
                                                    ?.faviconHostForBrightness(
                                                      isDark: context.isDark,
                                                    ) ??
                                                url,
                                            brandIconId:
                                                descriptor?.brandIconId,
                                            customIconSvg: descriptor
                                                ?.customIconSvgForBrightness(
                                                  isDark: context.isDark,
                                                ),
                                            preserveCustomIconColors:
                                                descriptor
                                                    ?.preserveCustomIconColorsForBrightness(
                                                      isDark: context.isDark,
                                                    ) ??
                                                false,
                                            size: 12.5,
                                            iconPreference:
                                                chipRegistry.iconPreference,
                                            fallbackColor: colors.accentPrimary,
                                          ),
                                          const SizedBox(width: 5.5),
                                          if (descriptor?.kindBadge != null) ...[
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 4,
                                                    vertical: 0.5,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: colors.bgAccentSubtle,
                                                borderRadius:
                                                    BorderRadius.circular(3.5),
                                              ),
                                              child: Text(
                                                descriptor!.kindBadge!,
                                                maxLines: 1,
                                                softWrap: false,
                                                style:
                                                    PolyglotTypography.monoBadge(
                                                      colors.accentPrimary,
                                                      size: 9,
                                                      weight: FontWeight.w600,
                                                    ),
                                              ),
                                            ),
                                            const SizedBox(width: 4.5),
                                          ],
                                          Flexible(
                                            child: Text(
                                              sourceLabel,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style:
                                                  PolyglotTypography.monoBadge(
                                                    colors.accentPrimary,
                                                    size: 10.5,
                                                    weight: FontWeight.w500,
                                                  ),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          Icon(
                                            Icons.north_east_rounded,
                                            size: 10,
                                            color: colors.textMuted,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  static Widget _buildHeaderTitleText({
    required String headerTitle,
    required TextStyle style,
    required bool useMiddleEllipsis,
    required String? tooltip,
  }) {
    final Widget textWidget = useMiddleEllipsis
        ? MiddleEllipsisPathText(path: headerTitle, style: style)
        : Text(
            headerTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          );
    if (tooltip == null) return textWidget;
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: textWidget,
    );
  }

  static CompactedToolTarget? _resolveCompactedTarget(
    ToolCallEntry entry, {
    required String workspacePath,
    required WorkspacePathCatalog workspacePathCatalog,
    _BranchToolCallDetails? branchDetails,
    PolyglotToolPresentation? polyglotPresentation,
    _ScheduleCallDetails? scheduleDetails,
  }) {
    if (branchDetails != null ||
        scheduleDetails != null ||
        polyglotPresentation != null) {
      return null;
    }

    if (entry.isEditKind && entry.diffs.length == 1) {
      return WorkspacePathCompactor.compactFilePath(
        entry.diffs.first.path,
        sessionWorkspacePath: workspacePath,
        catalog: workspacePathCatalog,
      );
    }

    final isFileTool =
        entry.kind == 'read' || entry.isEditKind || entry.isDeleteKind;
    if (isFileTool && entry.locations.length == 1) {
      final loc = entry.locations.first;
      return WorkspacePathCompactor.compactFilePath(
        loc.path,
        sessionWorkspacePath: workspacePath,
        catalog: workspacePathCatalog,
        lineSuffix: loc.line != null ? '${loc.line}' : null,
      );
    }

    if (isFileTool || (entry.locations.isNotEmpty && !entry.isExecuteKind)) {
      final extracted = WorkspacePathCompactor.extractFileTitlePath(
        entry.title,
      );
      if (extracted != null) {
        return WorkspacePathCompactor.compactFilePath(
          extracted.path,
          sessionWorkspacePath: workspacePath,
          catalog: workspacePathCatalog,
          lineSuffix: extracted.lineSuffix,
        );
      }
    }

    if (entry.isExecuteKind) {
      final candidate = entry.title.trim().isNotEmpty
          ? entry.title
          : (entry.commandPreview ?? '');
      if (candidate.isNotEmpty) {
        return WorkspacePathCompactor.compactShellCommand(
          candidate,
          sessionWorkspacePath: workspacePath,
          catalog: workspacePathCatalog,
        );
      }
    }

    return null;
  }

  static String _resolveHeaderTitle(
    ToolCallEntry entry, {
    required AppLocalizations l10n,
    required String workspacePath,
    _BranchToolCallDetails? branchDetails,
    PolyglotToolPresentation? polyglotPresentation,
    _SearchCallDetails? searchDetails,
    _ScheduleCallDetails? scheduleDetails,
  }) {
    if (branchDetails != null) {
      return branchDetails.headerSummary(l10n);
    }
    if (scheduleDetails != null) {
      return scheduleDetails.headerSummary(l10n);
    }
    if (polyglotPresentation != null) {
      return polyglotPresentation.headerLine;
    }
    if (entry.isEditKind && entry.diffs.length == 1) {
      return displayRelativePath(entry.diffs.first.path, workspacePath);
    }
    final trimmed = entry.title.trim();
    final summary = searchDetails?.headerSummary;
    if (summary != null && summary.isNotEmpty) {
      if (trimmed.isEmpty) return summary;
      if (trimmed.endsWith(':')) return '$trimmed $summary';
      final lowerTitle = trimmed.toLowerCase();
      final lowerSummary = summary.toLowerCase();
      if (!lowerTitle.contains(lowerSummary)) {
        return '$trimmed: $summary';
      }
    }
    return entry.title;
  }

  static String _shortSourceLabel(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || uri.host.isEmpty) return rawUrl;
    final host = uri.host.replaceFirst(RegExp(r'^www\.'), '');
    final segments = safeUriPathSegments(uri).where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return host;
    final tail = segments.last;
    return '$host/$tail';
  }

  static String? _kindLabel(ToolCallEntry entry, AppLocalizations l10n) =>
      switch (entry.kind) {
        'read' => l10n.toolKindRead,
        'edit' => l10n.toolKindEdit,
        'delete' => l10n.toolKindDelete,
        'execute' => l10n.toolKindRun,
        'search' => l10n.toolKindSearch,
        'fetch' => l10n.toolKindFetch,
        'think' => l10n.toolKindThink,
        final other? when other.isNotEmpty => other.toUpperCase(),
        _ => null,
      };

  static String _formatRawInput(Object raw) {
    try {
      return const JsonEncoder.withIndent('  ').convert(raw);
    } catch (_) {
      return raw.toString();
    }
  }
}

/// Normalized search/fetch metadata extracted across Grok (`XSearch`/`WebSearch`
/// backend payloads stored in `rawOutput`), Codex, and Antigravity tool calls.
@immutable
final class _SearchCallDetails {
  const _SearchCallDetails({
    this.query,
    this.targetUrl,
    this.metaChips = const [],
    this.sources = const [],
  });

  final String? query;
  final String? targetUrl;
  final List<String> metaChips;
  final List<String> sources;

  String? get headerSummary => query ?? targetUrl;

  static _SearchCallDetails? extract(
    ToolCallEntry entry,
    AppLocalizations l10n,
  ) {
    final isSearchOrFetch =
        entry.kind == 'search' ||
        entry.kind == 'fetch' ||
        entry.title.toLowerCase().contains('search');
    if (!isSearchOrFetch) return null;

    String? query;
    String? targetUrl;
    final meta = <String>[];
    final sources = <String>[];
    final seenSources = <String>{};

    void addSource(String? raw) {
      final cleaned = raw?.trim();
      if (cleaned == null || cleaned.isEmpty) return;
      if (seenSources.add(cleaned)) sources.add(cleaned);
    }

    void addMeta(String label) {
      if (label.isNotEmpty && !meta.contains(label)) meta.add(label);
    }

    void inspectParamsMap(Map<Object?, Object?> map) {
      query ??= _firstNonEmptyString(map, const [
        'query',
        'q',
        'search_query',
        'searchQuery',
        'pattern',
        'keywords',
        'term',
      ]);
      targetUrl ??= _firstNonEmptyString(map, const [
        'url',
        'uri',
        'href',
        'page_url',
      ]);

      final mode = _firstNonEmptyString(map, const ['mode', 'search_mode']);
      if (mode != null) addMeta(l10n.toolSearchMetaMode(mode));
      final domain = _firstNonEmptyString(map, const ['domain', 'site']);
      if (domain != null) addMeta(l10n.toolSearchMetaDomain(domain));
      final fromDate = _firstNonEmptyString(map, const ['from_date', 'fromDate']);
      final toDate = _firstNonEmptyString(map, const ['to_date', 'toDate']);
      if (fromDate != null && toDate != null) {
        addMeta('$fromDate → $toDate');
      } else if (fromDate != null) {
        addMeta(l10n.toolSearchMetaFrom(fromDate));
      } else if (toDate != null) {
        addMeta(l10n.toolSearchMetaTo(toDate));
      }
      final limit = map['limit'] ?? map['max_results'] ?? map['count'];
      if (limit is num && limit > 0) {
        addMeta(l10n.toolSearchMetaLimit(limit.toInt()));
      }

      final rawSources = map['sources'] ?? map['urls'] ?? map['results'];
      if (rawSources is List<Object?>) {
        for (final item in rawSources) {
          if (item is String) {
            addSource(item);
          } else if (item is Map<Object?, Object?>) {
            addSource(_firstNonEmptyString(item, const ['url', 'href', 'uri']));
          }
        }
      }
    }

    Map<Object?, Object?>? decodeJsonObject(Object? raw) {
      if (raw is Map<Object?, Object?>) return raw;
      if (raw is String && raw.trim().startsWith('{')) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map<Object?, Object?>) return decoded;
        } catch (_) {
          // Ignore malformed JSON strings.
        }
      }
      return null;
    }

    // 1. Inspect `rawOutput` first (Grok backend XSearch/WebSearch places the
    //    actual query, tool sub-name, and source URLs in `rawOutput`).
    final outMap = decodeJsonObject(entry.rawOutput);
    if (outMap != null) {
      final toolSubName = _firstNonEmptyString(outMap, const ['name']);
      if (toolSubName != null) {
        addMeta(toolSubName.replaceAll('_', ' '));
      }
      final nestedInput = decodeJsonObject(outMap['input']);
      if (nestedInput != null) {
        inspectParamsMap(nestedInput);
      }
      final action = decodeJsonObject(outMap['action']);
      if (action != null) {
        final actionType = _firstNonEmptyString(action, const ['type']);
        if (actionType != null && actionType != 'search') {
          addMeta(actionType.replaceAll('_', ' '));
        }
        inspectParamsMap(action);
      }
      inspectParamsMap(outMap);
    }

    // 2. Inspect `rawInput` (Antigravity / Codex / generic MCP search tools).
    final inMap = decodeJsonObject(entry.rawInput);
    if (inMap != null) {
      inspectParamsMap(inMap);
    }

    if (query == null && targetUrl == null && sources.isEmpty) {
      return null;
    }
    return _SearchCallDetails(
      query: query,
      targetUrl: targetUrl,
      metaChips: List<String>.unmodifiable(meta),
      sources: List<String>.unmodifiable(sources),
    );
  }

  static String? _firstNonEmptyString(
    Map<Object?, Object?> map,
    List<String> keys,
  ) {
    for (final k in keys) {
      final v = map[k];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    return null;
  }
}

/// Normalized metadata for Antigravity's built-in `schedule` tool calls
/// (one-shot timers with `DurationSeconds` or recurring `CronExpression` jobs).
@immutable
final class _ScheduleCallDetails {
  const _ScheduleCallDetails({
    this.durationSeconds,
    this.cronExpression,
    this.prompt,
    this.timerCondition,
    this.isDaemon = false,
    this.exactTiming = false,
    this.maxIterations,
  });

  final int? durationSeconds;
  final String? cronExpression;
  final String? prompt;
  final String? timerCondition;
  final bool isDaemon;
  final bool exactTiming;
  final int? maxIterations;

  bool get isCron => cronExpression != null && cronExpression!.isNotEmpty;

  String badgeLabel(AppLocalizations l10n) =>
      isCron ? l10n.toolScheduleBadgeCron : l10n.toolScheduleBadgeTimer;

  String timingLabel(AppLocalizations l10n) {
    if (isCron) return cronExpression!;
    final secs = durationSeconds;
    if (secs != null && secs >= 0) return _formatDurationSeconds(secs);
    return l10n.toolScheduleFallbackTiming;
  }

  String? headerPill(AppLocalizations l10n) {
    if (isDaemon) return l10n.toolSchedulePillDaemon;
    final cond = timerCondition?.trim().toLowerCase();
    if (cond == 'any') return l10n.toolSchedulePillCancelOnReply;
    if (maxIterations != null && maxIterations! > 0) {
      return l10n.toolSchedulePillMax(maxIterations!);
    }
    return null;
  }

  String headerSummary(AppLocalizations l10n) {
    final timing = timingLabel(l10n);
    final p = prompt?.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (p != null && p.isNotEmpty) {
      return '$timing · $p';
    }
    return isCron
        ? l10n.toolScheduleSummaryCron(timing)
        : l10n.toolScheduleSummaryWait(timing);
  }

  List<String> metaChips(AppLocalizations l10n) {
    final chips = <String>[];
    final cond = timerCondition?.trim();
    if (cond != null && cond.isNotEmpty && cond.toLowerCase() != 'never') {
      chips.add(
        cond.toLowerCase() == 'any'
            ? l10n.toolScheduleChipCancelMsg
            : l10n.toolScheduleChipCancelCond(cond),
      );
    }
    if (isDaemon) chips.add(l10n.toolScheduleChipDaemon);
    if (exactTiming) chips.add(l10n.toolScheduleChipExactTiming);
    if (maxIterations != null && maxIterations! > 0) {
      chips.add(
        maxIterations == 1
            ? l10n.toolScheduleChipMaxRunsOne(maxIterations!)
            : l10n.toolScheduleChipMaxRunsMany(maxIterations!),
      );
    }
    return chips;
  }

  static String _formatDurationSeconds(int totalSeconds) {
    if (totalSeconds < 60) return '${totalSeconds}s';
    final days = totalSeconds ~/ 86400;
    final hours = (totalSeconds % 86400) ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    final parts = <String>[
      if (days > 0) '${days}d',
      if (hours > 0) '${hours}h',
      if (minutes > 0) '${minutes}m',
      if (seconds > 0 && days == 0) '${seconds}s',
    ];
    return parts.join(' ');
  }

  static _ScheduleCallDetails? extract(ToolCallEntry entry) {
    final inMap = _decodeJsonMap(entry.rawInput);
    final titleLower = entry.title.trim().toLowerCase();
    final isScheduleTitle =
        titleLower == 'schedule' ||
        titleLower == 'run schedule' ||
        titleLower.endsWith(' schedule');

    if (inMap == null) return null;

    final durationRaw =
        inMap['DurationSeconds'] ??
        inMap['durationSeconds'] ??
        inMap['duration_seconds'];
    final durationSeconds = durationRaw is num
        ? durationRaw.toInt()
        : (durationRaw is String ? int.tryParse(durationRaw.trim()) : null);
    final cronExpression = _firstString(inMap, const [
      'CronExpression',
      'cronExpression',
      'cron_expression',
    ]);
    final prompt = _firstString(inMap, const ['Prompt', 'prompt']);
    final timerCondition = _firstString(inMap, const [
      'TimerCondition',
      'timerCondition',
      'timer_condition',
    ]);
    final isDaemon =
        inMap['IsDaemon'] == true ||
        inMap['isDaemon'] == true ||
        inMap['is_daemon'] == true;
    final exactTiming =
        inMap['ExactTiming'] == true ||
        inMap['exactTiming'] == true ||
        inMap['exact_timing'] == true;
    final maxIterRaw =
        inMap['MaxIterations'] ??
        inMap['maxIterations'] ??
        inMap['max_iterations'];
    final maxIterations = maxIterRaw is num
        ? maxIterRaw.toInt()
        : (maxIterRaw is String ? int.tryParse(maxIterRaw.trim()) : null);

    final hasScheduleFields =
        durationSeconds != null ||
        (cronExpression != null && cronExpression.isNotEmpty);
    if (!hasScheduleFields && !(isScheduleTitle && prompt != null)) {
      return null;
    }

    return _ScheduleCallDetails(
      durationSeconds: durationSeconds,
      cronExpression: cronExpression,
      prompt: prompt,
      timerCondition: timerCondition,
      isDaemon: isDaemon,
      exactTiming: exactTiming,
      maxIterations: maxIterations,
    );
  }

  static Map<Object?, Object?>? _decodeJsonMap(Object? raw) {
    if (raw is Map<Object?, Object?>) return raw;
    if (raw is String && raw.trim().startsWith('{')) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<Object?, Object?>) return decoded;
      } catch (_) {}
    }
    return null;
  }

  static String? _firstString(Map<Object?, Object?> map, List<String> keys) {
    for (final k in keys) {
      final v = map[k];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    return null;
  }
}

enum _BranchToolKind { fanout, returnBranch, peek }

/// Structured Aerospace metadata for Polyglot's ADR 0007 branch MCP tools:
/// `polyglot_branch_fanout`, `polyglot_branch_return`, and `polyglot_branch_peek`.
@immutable
final class _BranchToolCallDetails {
  const _BranchToolCallDetails({
    required this.kind,
    this.targets = const <String>[],
    this.sessionId,
    this.branchId,
    this.readBranchId,
    this.returnPolicy,
    this.prompt,
    this.summary,
  });

  final _BranchToolKind kind;
  final List<String> targets;
  final String? sessionId;
  final String? branchId;
  final String? readBranchId;
  final BranchReturnPolicy? returnPolicy;
  final String? prompt;
  final String? summary;

  String badgeLabel(AppLocalizations l10n) => l10n.branchToolBadge;

  String title(AppLocalizations l10n) => switch (kind) {
    _BranchToolKind.fanout => l10n.branchToolFanoutTitle,
    _BranchToolKind.returnBranch => l10n.branchToolReturnTitle,
    _BranchToolKind.peek =>
      readBranchId != null && readBranchId!.isNotEmpty
          ? l10n.branchToolPeekTargetLabel(readBranchId!)
          : l10n.branchToolPeekTitle,
  };

  String headerSummary(AppLocalizations l10n) => switch (kind) {
    _BranchToolKind.fanout => targets.isNotEmpty
        ? '${l10n.branchToolFanoutTitle} · ${targets.join(', ')}'
        : l10n.branchToolFanoutTitle,
    _BranchToolKind.returnBranch => summary != null && summary!.isNotEmpty
        ? '${l10n.branchToolReturnTitle} · ${summary!.replaceAll(RegExp(r'\s+'), ' ').trim()}'
        : (branchId != null && branchId!.isNotEmpty
              ? '${l10n.branchToolReturnTitle} · $branchId'
              : l10n.branchToolReturnTitle),
    _BranchToolKind.peek => readBranchId != null && readBranchId!.isNotEmpty
        ? l10n.branchToolPeekTargetLabel(readBranchId!)
        : l10n.branchToolPeekTitle,
  };

  static final RegExp _fileExtensionPattern = RegExp(
    r'\.(json|ya?ml|toml|md|txt|dart|rs|ts|tsx|js|jsx|py|go|sh|ps1|xml|ini|cfg)\b',
  );

  static Object? _lookupIgnoreCase(Map<Object?, Object?> map, String key) {
    if (map.containsKey(key)) return map[key];
    final target = key.toLowerCase();
    for (final e in map.entries) {
      if (e.key is String && (e.key! as String).toLowerCase() == target) {
        return e.value;
      }
    }
    return null;
  }

  /// Deep-unwraps MCP / ACP tool payloads (`arguments`, `input`, `params`,
  /// `payload`, `args`, `data`, `result`, and MCP `content[].text` JSON blocks,
  /// matched case-insensitively) returning inner maps before outer wrappers
  /// (ADR 0007 v2 `#11`).
  static List<Map<Object?, Object?>> _unwrapMaps(Object? raw, {int depth = 0}) {
    if (raw == null || depth > 4) return const <Map<Object?, Object?>>[];
    final root = _ScheduleCallDetails._decodeJsonMap(raw);
    if (root == null) return const <Map<Object?, Object?>>[];
    final ordered = <Map<Object?, Object?>>[
      for (final k in const ['arguments', 'input', 'params', 'payload', 'args', 'data', 'result'])
        if (_lookupIgnoreCase(root, k) case final nested?)
          ..._unwrapMaps(nested, depth: depth + 1),
      if (_lookupIgnoreCase(root, 'content') case final List<Object?> content)
        for (final item in content)
          if (item is Map<Object?, Object?>)
            if (_lookupIgnoreCase(item, 'text') case final String text)
              if (text.trim().startsWith('{'))
                ..._unwrapMaps(text, depth: depth + 1),
      root,
    ];
    return ordered;
  }

  static String? _firstStringIgnoreCase(Map<Object?, Object?> map, List<String> keys) {
    for (final k in keys) {
      if (_lookupIgnoreCase(map, k) case final String v when v.trim().isNotEmpty) {
        return v.trim();
      }
    }
    return null;
  }

  static String? _firstStringAcross(List<Map<Object?, Object?>> maps, List<String> keys) {
    for (final map in maps) {
      if (_firstStringIgnoreCase(map, keys) case final found?) return found;
    }
    return null;
  }

  static Object? _firstValueAcross(List<Map<Object?, Object?>> maps, List<String> keys) {
    for (final map in maps) {
      for (final k in keys) {
        if (_lookupIgnoreCase(map, k) case final v?) return v;
      }
    }
    return null;
  }

  static _BranchToolKind? _detectBranchKind(String candidate) {
    final lower = candidate.trim().toLowerCase();
    if (lower.contains('polyglot_branch_fanout') ||
        lower.contains('branch_fanout')) {
      return _BranchToolKind.fanout;
    }
    if (lower.contains('polyglot_branch_return') ||
        lower.contains('branch_return')) {
      return _BranchToolKind.returnBranch;
    }
    if (lower.contains('polyglot_branch_peek') ||
        lower.contains('branch_peek')) {
      return _BranchToolKind.peek;
    }
    return null;
  }

  static _BranchToolCallDetails? extract(ToolCallEntry entry) {
    final kindLower = entry.kind?.trim().toLowerCase();
    // Exclude file reads/edits/deletes/moves/searches and any tool with file
    // locations or diffs so reading an MCP tool schema file (e.g.
    // `File /.../mcp/polyglot_app/polyglot_branch_fanout.json`) renders as a
    // normal READ row instead of a false BRANCH card.
    if (kindLower == 'read' ||
        kindLower == 'edit' ||
        kindLower == 'delete' ||
        kindLower == 'move' ||
        kindLower == 'search' ||
        entry.locations.isNotEmpty ||
        entry.diffs.isNotEmpty) {
      return null;
    }

    final lower = entry.title.trim().toLowerCase();
    if (lower.startsWith('file ') ||
        lower.endsWith('.json') ||
        _fileExtensionPattern.hasMatch(lower)) {
      return null;
    }

    final inMaps = _unwrapMaps(entry.rawInput);
    final rawToolName = _firstStringAcross(inMaps, const [
      'toolName',
      'tool_name',
      'name',
    ]);
    final kind =
        _detectBranchKind(entry.title) ??
        (rawToolName != null ? _detectBranchKind(rawToolName) : null);
    if (kind == null) return null;

    final outMaps = _unwrapMaps(entry.rawOutput);
    final allMaps = <Map<Object?, Object?>>[...inMaps, ...outMaps];

    final targets = <String>[];
    final rawTargets = _firstValueAcross(inMaps, const ['targets']);
    if (rawTargets is List<Object?>) {
      for (final t in rawTargets) {
        if (t is String && t.trim().isNotEmpty) {
          targets.add(t.trim());
        } else if (t is Map<Object?, Object?>) {
          final id = _firstStringIgnoreCase(t, const [
            'agentProfileId',
            'agent_profile_id',
            'agentId',
            'agent',
          ]);
          if (id != null) targets.add(id);
        }
      }
    }

    final sessionId = _firstStringAcross(allMaps, const [
      'targetSessionId',
      'target_session_id',
      'sessionId',
      'session_id',
    ]);

    String? readBranchId = _firstStringAcross(allMaps, const [
      'readBranchId',
      'read_branch_id',
      'targetBranchId',
      'target_branch_id',
      'peerBranchId',
      'peer_branch_id',
    ]);
    if (readBranchId == null) {
      final nestedTarget = _firstValueAcross(outMaps, const [
        'readBranch',
        'read_branch',
        'targetBranch',
        'target_branch',
        'peerBranch',
        'peer_branch',
      ]);
      if (nestedTarget is Map<Object?, Object?>) {
        readBranchId = _firstStringIgnoreCase(nestedTarget, const [
          'branchId',
          'branch_id',
          'id',
        ]);
      }
    }

    String? branchId = _firstStringAcross(allMaps, const [
      'branchId',
      'branch_id',
      'callerBranchId',
      'caller_branch_id',
    ]);
    if (branchId == null) {
      final outBranches = _firstValueAcross(outMaps, const ['branches']);
      if (outBranches is List<Object?> &&
          outBranches.isNotEmpty &&
          outBranches.first is Map<Object?, Object?>) {
        branchId = _firstStringIgnoreCase(
          outBranches.first! as Map<Object?, Object?>,
          const ['branchId', 'branch_id'],
        );
      }
    }

    final rawPolicy = _firstStringAcross(inMaps, const [
      'returnPolicy',
      'return_policy',
    ]);
    final autoLandFlag = _firstValueAcross(inMaps, const [
      'autoLand',
      'auto_land',
    ]);
    final returnPolicy =
        BranchReturnPolicy.tryFromWire(rawPolicy) ??
        (autoLandFlag == true ? BranchReturnPolicy.direct : null);
    final prompt = _firstStringAcross(inMaps, const ['prompt', 'Prompt']);
    final summary = _firstStringAcross(inMaps, const [
      'summary',
      'summaryText',
      'summary_text',
    ]);

    return _BranchToolCallDetails(
      kind: kind,
      targets: List<String>.unmodifiable(targets),
      sessionId: sessionId,
      branchId: branchId,
      readBranchId: readBranchId,
      returnPolicy: returnPolicy,
      prompt: prompt,
      summary: summary,
    );
  }
}

/// Compact Project / Git worktree scope pill prepended to compacted file paths
/// and directory-switched shell commands in [ToolCallRow] headers (PLG-37).
final class _WorkspaceScopeChip extends StatelessWidget {
  const _WorkspaceScopeChip({
    super.key,
    required this.label,
    required this.isWorktreeScope,
    required this.maxWidth,
    required this.isDark,
    required this.colors,
  });

  final String label;
  final bool isWorktreeScope;
  final double maxWidth;
  final bool isDark;
  final PolyglotColors colors;

  @override
  Widget build(BuildContext context) {
    final accentColor = isWorktreeScope
        ? colors.accentPrimary
        : colors.textMuted;
    final bgColor = isWorktreeScope
        ? colors.accentPrimary.withValues(alpha: isDark ? 0.14 : 0.10)
        : colors.bgSubtle;

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: (isWorktreeScope ? colors.accentPrimary : colors.borderSubtle)
                .withValues(alpha: isWorktreeScope ? 0.28 : 0.6),
            width: 0.75,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isWorktreeScope) ...[
              Icon(Icons.call_split_rounded, size: 9.5, color: accentColor),
              const SizedBox(width: 3),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.monoBadge(
                  accentColor,
                  size: 9.5,
                  weight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
