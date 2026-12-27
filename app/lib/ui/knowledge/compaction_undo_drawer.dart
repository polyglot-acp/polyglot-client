import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../knowledge/knowledge_service.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../features/settings/settings_primitives.dart';
import 'knowledge_ui_models.dart';

/// Non-intrusive Compaction & Undo drawer/popover accessible from the Topics
/// sidebar header (`ADR 0016` N5).
///
/// Supports:
/// - `dryRun` evaluation preview displaying [CompactionEvalReport]
/// - `apply` (`autoWithUndo`) guarded by optimistic CAS `expectedRev`
/// - 1-click **Undo** on recent patches from the event-sourced patch log
final class CompactionUndoDrawer extends StatefulWidget {
  const CompactionUndoDrawer._({required this.knowledgeService});

  final KnowledgeService knowledgeService;

  /// Opens the Compaction & Undo popover dialog.
  static Future<void> show(
    BuildContext context, {
    required KnowledgeService knowledgeService,
  }) => showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: Colors.black.withValues(alpha: 0.34),
    transitionDuration: PolyglotMotion.fast(context),
    pageBuilder: (_, _, _) =>
        CompactionUndoDrawer._(knowledgeService: knowledgeService),
    transitionBuilder: (_, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: PolyglotMotion.easeOut,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );

  @override
  State<CompactionUndoDrawer> createState() => _CompactionUndoDrawerState();
}

final class _CompactionUndoDrawerState extends State<CompactionUndoDrawer> {
  CompactionEvalReport? _dryRunReport;
  String? _statusMessage;
  bool _statusIsError = false;
  String? _lastAppliedPatchId;

  void _runDryRun() {
    final outcome = widget.knowledgeService.runCompaction(dryRun: true);
    setState(() {
      _dryRunReport = outcome.report;
      _statusIsError = false;
      _statusMessage = outcome.report.hasChanges
          ? 'Preview ready: ${outcome.report.proposedOps.length} proposed changes.'
          : 'Taxonomy is already tidy — no compaction changes needed.';
    });
  }

  void _applyCompaction() {
    final outcome = widget.knowledgeService.runCompaction(
      dryRun: false,
      expectedRev: widget.knowledgeService.currentRev,
      actor: CurationActor.user,
    );
    final commit = outcome.commitResult;
    setState(() {
      _dryRunReport = outcome.report;
      if (commit != null && !commit.ok) {
        _statusIsError = true;
        _statusMessage = commit.error ?? 'Compaction could not be applied.';
        _lastAppliedPatchId = null;
      } else if (outcome.applied) {
        _statusIsError = false;
        _statusMessage =
            'Compaction applied (${commit?.appliedOpCount ?? 0} changes). You can undo anytime.';
        _lastAppliedPatchId = outcome.patchId;
      } else {
        _statusIsError = false;
        _statusMessage = 'Nothing to compact right now.';
        _lastAppliedPatchId = null;
      }
    });
  }

  void _undoPatch(String patchId) {
    final result = widget.knowledgeService.undoPatch(
      patchId,
      actor: CurationActor.user,
    );
    setState(() {
      if (result.ok) {
        _statusIsError = false;
        _statusMessage = 'Reverted curation patch cleanly.';
        if (_lastAppliedPatchId == patchId) {
          _lastAppliedPatchId = null;
        }
      } else {
        _statusIsError = true;
        _statusMessage = result.error ?? 'Unable to undo patch.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Focus(
        autofocus: true,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 500, maxHeight: 620),
            child: Material(
              color: Colors.transparent,
              child: Container(
                margin: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: colors.bgSubtle,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: colors.borderSubtle.withValues(alpha: 0.72),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.34),
                      blurRadius: 28,
                      offset: const Offset(0, 12),
                    ),
                  ],
                ),
                child: ListenableBuilder(
                  listenable: widget.knowledgeService,
                  builder: (context, _) {
                    final recentPatches = KnowledgeUiActions.listRecentPatches(
                      widget.knowledgeService,
                      limit: 20,
                    );
                    final activeFolders = widget.knowledgeService.store
                        .listFolders(includeArchived: false)
                        .length;
                    final activeTags = widget.knowledgeService.store
                        .listTags(includePruned: false)
                        .length;

                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 14, 12, 10),
                          child: Row(
                            children: [
                              Icon(
                                Icons.auto_fix_high_outlined,
                                size: 16,
                                color: colors.accentPrimary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Taxonomy Compaction & Undo',
                                  style: PolyglotTypography.uiLabel(
                                    colors.textPrimary,
                                    size: 14,
                                    weight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              SettingsIconButton(
                                icon: PolyglotIcons.close,
                                compact: true,
                                tooltip: 'Close',
                                onTap: () => Navigator.of(context).pop(),
                              ),
                            ],
                          ),
                        ),
                        Divider(
                          height: 1,
                          color: colors.borderSubtle.withValues(alpha: 0.45),
                        ),
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: colors.bgElevated,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: colors.borderSubtle.withValues(
                                        alpha: 0.5,
                                      ),
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              '$activeFolders active folders · $activeTags active tags',
                                              style: PolyglotTypography.uiLabel(
                                                colors.textPrimary,
                                                size: 12,
                                                weight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                          Text(
                                            'rev ${widget.knowledgeService.currentRev}',
                                            style: PolyglotTypography.monoBadge(
                                              colors.textMuted,
                                              size: 10,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'Prunes 30-day cold orphan tags, folds synonym aliases, and promotes recurring Inbox clusters with full undo.',
                                        style: PolyglotTypography.uiLabel(
                                          colors.textMuted,
                                          size: 11,
                                          weight: FontWeight.w400,
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 6,
                                        children: [
                                          SettingsButton(
                                            key: const ValueKey<String>(
                                              'compaction-dry-run-btn',
                                            ),
                                            label: 'Preview (Dry Run)',
                                            icon: Icons.visibility_outlined,
                                            compact: true,
                                            onTap: _runDryRun,
                                          ),
                                          SettingsButton(
                                            key: const ValueKey<String>(
                                              'compaction-apply-btn',
                                            ),
                                            label: 'Apply Compaction',
                                            icon: Icons.play_arrow_rounded,
                                            variant:
                                                SettingsButtonVariant.primary,
                                            compact: true,
                                            onTap: _applyCompaction,
                                          ),
                                        ],
                                      ),
                                      if (_statusMessage != null) ...[
                                        const SizedBox(height: 10),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 7,
                                          ),
                                          decoration: BoxDecoration(
                                            color:
                                                (_statusIsError
                                                        ? colors.statusDanger
                                                        : colors.accentPrimary)
                                                    .withValues(alpha: 0.10),
                                            borderRadius: BorderRadius.circular(
                                              7,
                                            ),
                                          ),
                                          child: Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  _statusMessage!,
                                                  style:
                                                      PolyglotTypography.uiLabel(
                                                        _statusIsError
                                                            ? colors
                                                                  .statusDanger
                                                            : colors
                                                                  .textPrimary,
                                                        size: 11.5,
                                                        weight: FontWeight.w500,
                                                      ),
                                                ),
                                              ),
                                              if (_lastAppliedPatchId !=
                                                  null) ...[
                                                const SizedBox(width: 8),
                                                SettingsButton(
                                                  key: const ValueKey<String>(
                                                    'compaction-banner-undo-btn',
                                                  ),
                                                  label: 'Undo',
                                                  compact: true,
                                                  variant:
                                                      SettingsButtonVariant
                                                          .quiet,
                                                  onTap: () => _undoPatch(
                                                    _lastAppliedPatchId!,
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ],
                                      if (_dryRunReport != null) ...[
                                        const SizedBox(height: 10),
                                        _CompactionReportSummary(
                                          report: _dryRunReport!,
                                          tagsById: <String, TagEntry>{
                                            for (final t
                                                in widget
                                                    .knowledgeService
                                                    .store
                                                    .listTags(
                                                      includePruned: true,
                                                    ))
                                              t.id: t,
                                          },
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  'RECENT CURATION PATCHES',
                                  style: PolyglotTypography.monoBadge(
                                    colors.textMuted,
                                    size: 10,
                                    weight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                if (recentPatches.isEmpty)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 12,
                                    ),
                                    child: Text(
                                      'No curation history yet.',
                                      style: PolyglotTypography.uiLabel(
                                        colors.textMuted,
                                        size: 12,
                                        weight: FontWeight.w400,
                                      ),
                                    ),
                                  )
                                else
                                  for (final entry in recentPatches)
                                    _PatchHistoryRow(
                                      entry: entry,
                                      onUndo: entry.canUndo &&
                                              !entry.alreadyReverted
                                          ? () => _undoPatch(
                                                entry.patch.patchId,
                                              )
                                          : null,
                                    ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _CompactionReportSummary extends StatelessWidget {
  const _CompactionReportSummary({
    required this.report,
    required this.tagsById,
  });

  final CompactionEvalReport report;
  final Map<String, TagEntry> tagsById;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      key: const ValueKey<String>('compaction-eval-report'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: colors.borderSubtle.withValues(alpha: 0.55),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _MetricBadge(
                label: 'Tags',
                value: '${report.activeTagsBefore} → ${report.activeTagsAfter}',
              ),
              _MetricBadge(
                label: 'Folders',
                value:
                    '${report.activeFoldersBefore} → ${report.activeFoldersAfter}',
              ),
              _MetricBadge(
                label: 'Ops',
                value: '${report.proposedOps.length}',
              ),
            ],
          ),
          if (report.promotedFolderNames.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Promote to folders: ${report.promotedFolderNames.join(', ')}',
              style: PolyglotTypography.uiLabel(
                colors.textPrimary,
                size: 11,
                weight: FontWeight.w500,
              ),
            ),
          ],
          if (report.prunedTagIds.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Prune cold tags: ${report.prunedTagIds.map((id) => '#${displayTagLabel(id, tagsById)}').join(', ')}',
              style: PolyglotTypography.uiLabel(
                colors.textSecondary,
                size: 11,
                weight: FontWeight.w400,
              ),
            ),
          ],
          if (report.synonymMerges.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Synonym merges: ${report.synonymMerges.length}',
              style: PolyglotTypography.uiLabel(
                colors.textSecondary,
                size: 11,
                weight: FontWeight.w400,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

final class _MetricBadge extends StatelessWidget {
  const _MetricBadge({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        '$label: $value',
        style: PolyglotTypography.monoBadge(
          colors.textSecondary,
          size: 10,
        ),
      ),
    );
  }
}

final class _PatchHistoryRow extends StatelessWidget {
  const _PatchHistoryRow({required this.entry, this.onUndo});

  final KnowledgePatchEntry entry;
  final VoidCallback? onUndo;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final patch = entry.patch;
    final actorLabel = switch (patch.actor) {
      CurationActor.user => 'You',
      CurationActor.agent => 'Agent',
      CurationActor.librarian => 'Librarian',
    };

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: colors.borderSubtle.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.headline,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12,
                    weight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$actorLabel · rev ${patch.rev ?? 0}',
                  style: PolyglotTypography.monoBadge(
                    colors.textMuted,
                    size: 10,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (entry.alreadyReverted)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: colors.bgCanvas,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                'Reverted',
                style: PolyglotTypography.monoBadge(
                  colors.textMuted,
                  size: 10,
                ),
              ),
            )
          else if (onUndo != null)
            SettingsButton(
              key: ValueKey<String>('patch-undo-${patch.patchId}'),
              label: 'Undo',
              compact: true,
              variant: SettingsButtonVariant.secondary,
              onTap: onUndo,
            ),
        ],
      ),
    );
  }
}
