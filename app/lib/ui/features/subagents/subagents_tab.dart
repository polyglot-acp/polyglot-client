import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../infra/desktop_window.dart';
import '../../../l10n/l10n.dart';
import '../../../session/session_controller.dart';
import '../../../session/transcript_models.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../transcript/markdown_view.dart';
import '../transcript/thought_row.dart';
import '../transcript/tool_call_row.dart';
import '../transcript/widgets/remote_catalog_detail_widgets.dart';
import '../transcript/widgets/transcript_history_pagination_pill.dart';

/// Restrained read-only Subagents inspector hosted inside the right
/// `ContextPanel` (`PLG-26` Plan B PoC; unified Desktop UI overhaul tracked in
/// `PLG-36`).
///
/// Displays all provider-managed [SubagentRecord]s tracked on the active
/// session and renders the selected subagent's isolated transcript entries
/// without cluttering the mainline transcript or competing with ADR 0007
/// side-branch forks.
final class SubagentsTab extends StatefulWidget {
  const SubagentsTab({
    super.key,
    required this.subagents,
    required this.entries,
    required this.workspacePath,
    this.session,
    this.focusedSubagentId,
    this.onOpenDiffInReview,
    this.onOpenFileLink,
    this.onOpenImage,
  });

  final List<SubagentRecord> subagents;
  final List<TranscriptEntry> entries;
  final String workspacePath;
  final SessionController? session;
  final String? focusedSubagentId;
  final ValueChanged<String>? onOpenDiffInReview;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final ValueChanged<String>? onOpenImage;

  @override
  State<SubagentsTab> createState() => _SubagentsTabState();
}

final class _SubagentsTabState extends State<SubagentsTab> {
  String? _selectedId;
  final Set<String> _expandedEntryIds = <String>{};
  final Set<String> _hydratedAttemptKeys = <String>{};
  bool _hydrateFrameScheduled = false;

  @override
  void initState() {
    super.initState();
    _selectedId = widget.focusedSubagentId ?? _pickDefaultId(widget.subagents);
    _maybeHydrateMissingSubagentEntries();
  }

  @override
  void didUpdateWidget(covariant SubagentsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      if (oldWidget.session != null) {
        collapseAllRemoteExpandedEntries(oldWidget.session!, _expandedEntryIds);
      }
      _expandedEntryIds.clear();
      _hydratedAttemptKeys.clear();
    }
    if (widget.focusedSubagentId != null &&
        widget.focusedSubagentId != oldWidget.focusedSubagentId &&
        widget.subagents.any((s) => s.id == widget.focusedSubagentId)) {
      _selectedId = widget.focusedSubagentId;
      _maybeHydrateMissingSubagentEntries();
      return;
    }
    if (_selectedId == null ||
        !widget.subagents.any((s) => s.id == _selectedId)) {
      _selectedId = _pickDefaultId(widget.subagents);
    }
    _maybeHydrateMissingSubagentEntries();
  }

  void _maybeHydrateMissingSubagentEntries() {
    final session = widget.session;
    if (session == null || widget.subagents.isEmpty || _hydrateFrameScheduled) {
      return;
    }
    final st = session.state;
    if (!st.hasMoreBefore || st.loadingMoreBefore) return;
    final selected = widget.subagents.firstWhere(
      (s) => s.id == _selectedId,
      orElse: () => widget.subagents.last,
    );
    if (selected.entryCount <= 0) return;
    final loadedCount = widget.entries
        .where((e) => !e.detached && e.subagentId == selected.id)
        .length;
    if (loadedCount >= selected.entryCount) return;
    final attemptKey = '${st.id}:${selected.id}';
    if (_hydratedAttemptKeys.contains(attemptKey)) return;
    _hydrateFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _hydrateFrameScheduled = false;
      if (!mounted || widget.session != session) return;
      final current = session.state;
      if (!current.hasMoreBefore || current.loadingMoreBefore) return;
      if (!_hydratedAttemptKeys.add(attemptKey)) return;
      if (session.isRemoteMirror) {
        unawaited(session.loadOlderEntries());
      } else {
        session.ensureAllEntriesLoaded();
      }
    });
  }

  @override
  void dispose() {
    if (widget.session != null) {
      collapseAllRemoteExpandedEntries(widget.session!, _expandedEntryIds);
    }
    _expandedEntryIds.clear();
    super.dispose();
  }

  static String? _pickDefaultId(List<SubagentRecord> subagents) {
    if (subagents.isEmpty) return null;
    for (final s in subagents.reversed) {
      if (s.status.isRunning) return s.id;
    }
    return subagents.last.id;
  }

  static Color _statusColor(PolyglotColors colors, SubagentStatus status) =>
      switch (status) {
        SubagentStatus.running => colors.accentPrimary,
        SubagentStatus.completed => colors.statusOk,
        SubagentStatus.failed => colors.statusDanger,
        SubagentStatus.idle || SubagentStatus.cancelled => colors.textMuted,
      };

  static String _statusLabel(AppLocalizations l10n, SubagentStatus status) =>
      switch (status) {
        SubagentStatus.running => l10n.subagentStatusRunning,
        SubagentStatus.idle => l10n.subagentStatusIdle,
        SubagentStatus.completed => l10n.subagentStatusCompleted,
        SubagentStatus.failed => l10n.subagentStatusFailed,
        SubagentStatus.cancelled => l10n.subagentStatusCancelled,
      };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;

    if (widget.subagents.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.hub_outlined,
                size: 22,
                color: colors.textMuted,
              ),
              const SizedBox(height: 10),
              Text(
                l10n.subagentsEmptyTitle,
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 12.5,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.subagentsEmptySubtitle,
                textAlign: TextAlign.center,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11.5,
                  weight: FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final selected = widget.subagents.firstWhere(
      (s) => s.id == _selectedId,
      orElse: () => widget.subagents.last,
    );
    final selectedEntries = widget.entries
        .where((e) => !e.detached && e.subagentId == selected.id)
        .toList(growable: false);
    final effectiveCount = math.max(selected.entryCount, selectedEntries.length);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Compact horizontal selector pills when 1+ subagents exist.
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < widget.subagents.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  _SubagentPill(
                    record: widget.subagents[i],
                    selected: widget.subagents[i].id == selected.id,
                    statusColor: _statusColor(
                      colors,
                      widget.subagents[i].status,
                    ),
                    onTap: () {
                      setState(() => _selectedId = widget.subagents[i].id);
                      _maybeHydrateMissingSubagentEntries();
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
        // Selected subagent metadata strip.
        Container(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                color: colors.borderSubtle.withValues(alpha: 0.35),
              ),
              bottom: BorderSide(
                color: colors.borderSubtle.withValues(alpha: 0.35),
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  StatusDot(
                    color: _statusColor(colors, selected.status),
                    size: 6,
                    pulsing: selected.status.isRunning,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      selected.displayLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${_statusLabel(l10n, selected.status)} · ${l10n.subagentsStepCount(effectiveCount)}',
                    style: PolyglotTypography.mono(
                      colors.textMuted,
                      size: 10.5,
                    ),
                  ),
                ],
              ),
              if (selected.description != null &&
                  selected.description!.trim().isNotEmpty &&
                  selected.description!.trim() != selected.title?.trim()) ...[
                const SizedBox(height: 4),
                Text(
                  selected.description!.trim(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 11.5,
                    weight: FontWeight.w400,
                  ),
                ),
              ],
              const SizedBox(height: 4),
              Text(
                l10n.subagentsReadOnlyNotice,
                style: PolyglotTypography.mono(
                  colors.textMuted.withValues(alpha: 0.85),
                  size: 10,
                ),
              ),
            ],
          ),
        ),
        // Remote-mirror older history affordance when earlier subagent entries
        // live more than one page back.
        if (widget.session != null &&
            widget.session!.isRemoteMirror &&
            selectedEntries.length < selected.entryCount &&
            (widget.session!.state.hasMoreBefore ||
                widget.session!.state.loadingMoreBefore ||
                widget.session!.state.loadMoreError != null))
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Center(
              child: TranscriptHistoryPaginationPill(
                state: widget.session!.state,
                onLoadOlder: () => unawaited(widget.session!.loadOlderEntries()),
              ),
            ),
          ),
        // Filtered subagent transcript stream.
        Expanded(
          child: selectedEntries.isEmpty
              ? Center(
                  child: (widget.session?.state.loadingMoreBefore ?? false)
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: colors.textMuted,
                          ),
                        )
                      : Text(
                          _statusLabel(l10n, selected.status),
                          style: PolyglotTypography.mono(
                            colors.textMuted,
                            size: 11,
                          ),
                        ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 18),
                  itemCount: selectedEntries.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final entry = selectedEntries[index];
                    final session = widget.session;
                    final remoteBinding = session != null
                        ? buildRemoteCatalogBinding(
                            session,
                            session.state,
                            entry.id,
                          )
                        : null;
                    return switch (entry) {
                      ToolCallEntry() => ToolCallRow(
                        key: ValueKey<String>('subagent-tool-${entry.id}'),
                        entry: entry,
                        workspacePath: widget.workspacePath,
                        initialExpanded: _expandedEntryIds.contains(entry.id),
                        onExpandedChanged: session != null
                            ? (expanded) => toggleRemoteTranscriptEntryExpanded(
                                session,
                                _expandedEntryIds,
                                entry.id,
                                expanded,
                              )
                            : null,
                        remoteCatalog: remoteBinding,
                        onOpenDiffInReview: widget.onOpenDiffInReview,
                        onPreviewFile: widget.onOpenFileLink != null
                            ? (path) => widget.onOpenFileLink!(
                                FileLinkTarget(
                                  path: DesktopWindow.resolveLocalPath(
                                    path,
                                    workspacePath: widget.workspacePath,
                                  ),
                                ),
                              )
                            : null,
                      ),
                      ThoughtEntry() => PolyglotThoughtRow(
                        key: ValueKey<String>('subagent-thought-${entry.id}'),
                        entry: entry,
                        compact: true,
                        initialExpanded: _expandedEntryIds.contains(entry.id),
                        onExpandedChanged: session != null
                            ? (expanded) => toggleRemoteTranscriptEntryExpanded(
                                session,
                                _expandedEntryIds,
                                entry.id,
                                expanded,
                              )
                            : null,
                        remoteCatalog: remoteBinding,
                        workspacePath: widget.workspacePath,
                        onOpenFileLink: widget.onOpenFileLink,
                        onOpenImage: widget.onOpenImage,
                      ),
                      AssistantMessageEntry() => Container(
                        key: ValueKey<String>('subagent-msg-${entry.id}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: colors.bgCanvas.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: colors.borderSubtle.withValues(alpha: 0.35),
                          ),
                        ),
                        child: PolyglotMarkdownView(
                          data: entry.text,
                          workspacePath: widget.workspacePath,
                          onOpenFileLink: widget.onOpenFileLink,
                          onOpenImage: widget.onOpenImage,
                        ),
                      ),
                      _ => const SizedBox.shrink(),
                    };
                  },
                ),
        ),
      ],
    );
  }
}

final class _SubagentPill extends StatelessWidget {
  const _SubagentPill({
    required this.record,
    required this.selected,
    required this.statusColor,
    required this.onTap,
  });

  final SubagentRecord record;
  final bool selected;
  final Color statusColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: AnimatedContainer(
        duration: PolyglotMotion.fast(context),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? colors.accentPrimary.withValues(alpha: 0.14)
              : colors.bgCanvas.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? colors.accentPrimary.withValues(alpha: 0.45)
                : colors.borderSubtle.withValues(alpha: 0.45),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            StatusDot(
              color: statusColor,
              size: 5.5,
              pulsing: record.status.isRunning,
            ),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: Text(
                record.displayLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  selected ? colors.textPrimary : colors.textSecondary,
                  size: 11.5,
                  weight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
            if (record.entryCount > 0) ...[
              const SizedBox(width: 5),
              Text(
                '${record.entryCount}',
                style: PolyglotTypography.mono(
                  colors.textMuted,
                  size: 10,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
