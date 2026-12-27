import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../knowledge/knowledge_distillation_service.dart';
import '../../knowledge/knowledge_service.dart';
import '../design/polyglot_theme.dart';
import '../features/settings/settings_primitives.dart';
import 'knowledge_shared_widgets.dart';

/// Shared Stage 2 "Distill Session → KB" workflow with automatic fallback to
/// [CrystallizeCardDialog] when no session is active or no headless
/// [KnowledgeDistillationService] is attached.
Future<({String? message, bool isError, KnowledgeCard? createdCard})>
runDistillSessionOrCrystallize(
  BuildContext context, {
  required KnowledgeService knowledgeService,
  String? activeSessionId,
  String? activeNodeId,
  String? folderId,
}) async {
  final sessionId = activeSessionId?.trim() ?? '';
  if (sessionId.isEmpty) {
    final created = await CrystallizeCardDialog.show(
      context,
      knowledgeService: knowledgeService,
      initialFolderId: folderId,
      activeSessionId: activeSessionId,
      activeNodeId: activeNodeId,
    );
    return (
      message: created != null ? 'Crystallized "${created.title}".' : null,
      isError: false,
      createdCard: created,
    );
  }

  try {
    final outcome = await knowledgeService.distillSession(
      DistillationRequest(
        sessionId: sessionId,
        nodeId: activeNodeId,
        folderId: folderId,
        actor: CurationActor.user,
      ),
    );
    if (outcome.ok && outcome.committedCards.isNotEmpty) {
      final count = outcome.committedCards.length;
      return (
        message: 'Distilled $count ${count == 1 ? 'card' : 'cards'} to KB.',
        isError: false,
        createdCard: null,
      );
    }
    return (
      message: outcome.error ?? 'No new cards distilled from session.',
      isError: !outcome.ok,
      createdCard: null,
    );
  } on StateError {
    if (!context.mounted) {
      return (message: null, isError: false, createdCard: null);
    }
    // Headless distillation service not attached; gracefully fall back to
    // manual Crystallize dialog pre-anchored to the active session.
    final created = await CrystallizeCardDialog.show(
      context,
      knowledgeService: knowledgeService,
      initialFolderId: folderId,
      activeSessionId: sessionId,
      activeNodeId: activeNodeId,
    );
    return (
      message: created != null ? 'Crystallized "${created.title}".' : null,
      isError: false,
      createdCard: created,
    );
  }
}

/// Lightweight modal dialog for manually crystallizing an atomic [KnowledgeCard]
/// directly via [KnowledgeService.crystallizeCard].
final class CrystallizeCardDialog extends StatefulWidget {
  const CrystallizeCardDialog._({
    required this.knowledgeService,
    this.initialFolderId,
    this.activeSessionId,
    this.activeNodeId,
  });

  final KnowledgeService knowledgeService;
  final String? initialFolderId;
  final String? activeSessionId;
  final String? activeNodeId;

  static Future<KnowledgeCard?> show(
    BuildContext context, {
    required KnowledgeService knowledgeService,
    String? initialFolderId,
    String? activeSessionId,
    String? activeNodeId,
  }) => showKnowledgeDialog<KnowledgeCard>(
    context,
    builder: (_) => CrystallizeCardDialog._(
      knowledgeService: knowledgeService,
      initialFolderId: initialFolderId,
      activeSessionId: activeSessionId,
      activeNodeId: activeNodeId,
    ),
  );

  @override
  State<CrystallizeCardDialog> createState() => _CrystallizeCardDialogState();
}

final class _CrystallizeCardDialogState extends State<CrystallizeCardDialog> {
  final TextEditingController _titleCtrl = TextEditingController();
  final TextEditingController _summaryCtrl = TextEditingController();
  final TextEditingController _entitiesCtrl = TextEditingController();
  final TextEditingController _tagsCtrl = TextEditingController();

  String? _selectedFolderId;
  bool _anchorToSession = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _selectedFolderId = widget.initialFolderId;
    _anchorToSession = (widget.activeSessionId?.trim().isNotEmpty ?? false);
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _summaryCtrl.dispose();
    _entitiesCtrl.dispose();
    _tagsCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final title = _titleCtrl.text.trim();
    final summary = _summaryCtrl.text.trim();
    if (title.isEmpty || summary.isEmpty) {
      setState(() => _error = 'Title and summary are required.');
      return;
    }

    final entities = _entitiesCtrl.text
        .split(RegExp(r'[\n,]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
    final tags = _tagsCtrl.text
        .split(RegExp(r'[\n,]'))
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .take(KnowledgeGuardrails.maxTagsPerItem)
        .toList(growable: false);

    final sessionId = widget.activeSessionId?.trim() ?? '';
    final effectiveNodeId = (widget.activeNodeId?.trim().isNotEmpty ?? false)
        ? widget.activeNodeId!.trim()
        : widget.knowledgeService.authorityNodeId;
    final anchors = <SourceAnchor>[
      SourceAnchor(
        nodeId: effectiveNodeId,
        sessionId: (_anchorToSession && sessionId.isNotEmpty)
            ? sessionId
            : 'manual-note',
      ),
    ];

    final outcome = widget.knowledgeService.crystallizeCard(
      title: title,
      summary: summary,
      entities: entities,
      topicTags: tags,
      updateFolder: true,
      folderId: _selectedFolderId,
      anchors: anchors,
      actor: CurationActor.user,
      reason: 'ui_crystallize_card',
    );
    if (!outcome.result.ok || outcome.card == null) {
      setState(
        () => _error = outcome.result.error ?? 'Failed to crystallize card.',
      );
      return;
    }
    Navigator.of(context).pop(outcome.card);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final folders = widget.knowledgeService.store.listFolders(
      includeArchived: false,
    );

    return KnowledgeDialogShell(
      icon: Icons.add_card_outlined,
      title: 'Crystallize Knowledge Card',
      maxWidth: 480,
      maxHeight: 620,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _LabeledField(
            fieldKey: const ValueKey<String>('crystallize-title-input'),
            label: 'Title',
            controller: _titleCtrl,
            hint: 'Concise conclusion, decision, or root cause',
          ),
          const SizedBox(height: 10),
          _LabeledField(
            fieldKey: const ValueKey<String>('crystallize-summary-input'),
            label: 'Summary',
            controller: _summaryCtrl,
            hint: 'Grounded durable summary',
            maxLines: 3,
          ),
          const SizedBox(height: 10),
          _LabeledField(
            fieldKey: const ValueKey<String>('crystallize-entities-input'),
            label: 'Verbatim entities (comma-separated)',
            controller: _entitiesCtrl,
            hint: 'e.g. SQLITE_BUSY, KnowledgeEngine, polyglot_knowledge.db',
          ),
          const SizedBox(height: 10),
          _LabeledField(
            fieldKey: const ValueKey<String>('crystallize-tags-input'),
            label: 'Topic tags (comma-separated)',
            controller: _tagsCtrl,
            hint: 'e.g. sqlite, architecture',
          ),
          const SizedBox(height: 12),
          Text(
            'Folder scope',
            style: PolyglotTypography.uiLabel(
              colors.textSecondary,
              size: 11.5,
              weight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              KnowledgeTagChip(
                label: 'Inbox',
                selected:
                    _selectedFolderId == null || _selectedFolderId!.isEmpty,
                onTap: () => setState(() => _selectedFolderId = null),
              ),
              for (final f in folders)
                KnowledgeTagChip(
                  label: f.policy.scope == FolderScope.isolated
                      ? '${f.name} (Isolated)'
                      : f.name,
                  selected: _selectedFolderId == f.id,
                  accentColor: f.policy.scope == FolderScope.isolated
                      ? colors.accentSecondary
                      : colors.accentPrimary,
                  onTap: () => setState(() => _selectedFolderId = f.id),
                ),
            ],
          ),
          if (widget.activeSessionId?.trim().isNotEmpty ?? false) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Link SourceAnchor to active session',
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 11.5,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
                Switch.adaptive(
                  value: _anchorToSession,
                  onChanged: (v) => setState(() => _anchorToSession = v),
                ),
              ],
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: PolyglotTypography.uiLabel(
                colors.statusDanger,
                size: 11.5,
                weight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          SettingsButton(
            label: 'Cancel',
            variant: SettingsButtonVariant.quiet,
            onTap: () => Navigator.of(context).pop(null),
          ),
          const SizedBox(width: 8),
          SettingsButton(
            key: const ValueKey<String>('crystallize-save-btn'),
            label: 'Crystallize',
            variant: SettingsButtonVariant.primary,
            onTap: _save,
          ),
        ],
      ),
    );
  }
}

final class _LabeledField extends StatelessWidget {
  const _LabeledField({
    required this.fieldKey,
    required this.label,
    required this.controller,
    required this.hint,
    this.maxLines = 1,
  });

  final Key fieldKey;
  final String label;
  final TextEditingController controller;
  final String hint;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: PolyglotTypography.uiLabel(
            colors.textSecondary,
            size: 11.5,
            weight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 5),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: colors.bgCanvas,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.7),
            ),
          ),
          child: TextField(
            key: fieldKey,
            controller: controller,
            maxLines: maxLines,
            style: PolyglotTypography.uiLabel(
              colors.textPrimary,
              size: 12,
              weight: FontWeight.w400,
            ),
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              contentPadding: EdgeInsets.zero,
              hintText: hint,
              hintStyle: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 11.5,
                weight: FontWeight.w400,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Modal preview / apply / 1-tap undo workflow for Stage 2 Auto-MOC
/// consolidation (`KnowledgeService.consolidate`).
final class KnowledgeConsolidateDialog extends StatefulWidget {
  const KnowledgeConsolidateDialog._({
    required this.knowledgeService,
    this.folderId,
  });

  final KnowledgeService knowledgeService;
  final String? folderId;

  static Future<void> show(
    BuildContext context, {
    required KnowledgeService knowledgeService,
    String? folderId,
  }) => showKnowledgeDialog<void>(
    context,
    builder: (_) => KnowledgeConsolidateDialog._(
      knowledgeService: knowledgeService,
      folderId: folderId,
    ),
  );

  @override
  State<KnowledgeConsolidateDialog> createState() =>
      _KnowledgeConsolidateDialogState();
}

final class _KnowledgeConsolidateDialogState
    extends State<KnowledgeConsolidateDialog> {
  KnowledgeConsolidationOutcome? _preview;
  String? _appliedPatchId;
  String? _statusMessage;
  bool _statusIsError = false;

  bool get _excludeIsolated =>
      widget.folderId == null || widget.folderId!.trim().isEmpty;

  void _runPreview() {
    final outcome = widget.knowledgeService.consolidate(
      dryRun: true,
      folderId: widget.folderId,
      excludeIsolatedFolders: _excludeIsolated,
    );
    setState(() {
      _preview = outcome;
      _statusIsError = false;
      _statusMessage = outcome.report.hasChanges
          ? 'Dry-run preview ready: ${outcome.report.proposedOps.length} proposed graph updates.'
          : 'Knowledge Base is already consolidated — no Auto-MOC changes needed.';
    });
  }

  void _apply() {
    final outcome = widget.knowledgeService.consolidate(
      dryRun: false,
      folderId: widget.folderId,
      expectedRev: widget.knowledgeService.currentRev,
      excludeIsolatedFolders: _excludeIsolated,
      actor: CurationActor.user,
    );
    final commit = outcome.commitResult;
    setState(() {
      _preview = outcome;
      if (commit != null && !commit.ok) {
        _statusIsError = true;
        _statusMessage = commit.error ?? 'Consolidation could not be applied.';
        _appliedPatchId = null;
      } else if (outcome.applied) {
        _statusIsError = false;
        _statusMessage =
            'Auto-MOC consolidation applied (${commit?.appliedOpCount ?? 0} updates).';
        _appliedPatchId = outcome.patchId;
      } else {
        _statusIsError = false;
        _statusMessage = 'No consolidation updates to apply.';
        _appliedPatchId = null;
      }
    });
  }

  void _undoApplied() {
    final patchId = _appliedPatchId;
    if (patchId == null) return;
    final res = widget.knowledgeService.undoPatch(
      patchId,
      actor: CurationActor.user,
    );
    setState(() {
      if (res.ok) {
        _statusIsError = false;
        _statusMessage = 'Reverted Auto-MOC consolidation cleanly.';
        _appliedPatchId = null;
      } else {
        _statusIsError = true;
        _statusMessage = res.error ?? 'Failed to undo consolidation.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final folder = widget.folderId != null
        ? widget.knowledgeService.store.getFolder(widget.folderId!)
        : null;
    final scopeText = folder != null
        ? 'Scope: ${folder.name}${folder.policy.scope == FolderScope.isolated ? ' (Isolated)' : ''}'
        : 'Scope: Mesh + Inbox (isolated folders excluded)';

    return KnowledgeDialogShell(
      icon: Icons.hub_outlined,
      title: 'Consolidate & Synthesize Auto-MOC',
      maxWidth: 500,
      maxHeight: 560,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            scopeText,
            style: PolyglotTypography.monoBadge(
              colors.textSecondary,
              size: 10.5,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Runs the O(1) grounded Auto-MOC consolidator: attaches unclustered atomic cards to existing hubs first, synthesizes new Auto-MOCs only at high hysteresis, and never modifies user-pinned cards.',
            style: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 11.5,
              weight: FontWeight.w400,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              SettingsButton(
                key: const ValueKey<String>('kb-consolidate-dry-run-btn'),
                label: 'Preview (Dry Run)',
                icon: Icons.visibility_outlined,
                compact: true,
                onTap: _runPreview,
              ),
              SettingsButton(
                key: const ValueKey<String>('kb-consolidate-apply-btn'),
                label: 'Apply Consolidation',
                icon: Icons.play_arrow_rounded,
                variant: SettingsButtonVariant.primary,
                compact: true,
                onTap: _apply,
              ),
            ],
          ),
          if (_statusMessage != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: (_statusIsError
                        ? colors.statusDanger
                        : colors.accentPrimary)
                    .withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _statusMessage!,
                      style: PolyglotTypography.uiLabel(
                        _statusIsError
                            ? colors.statusDanger
                            : colors.textPrimary,
                        size: 11.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (_appliedPatchId != null) ...[
                    const SizedBox(width: 8),
                    SettingsButton(
                      key: const ValueKey<String>('kb-consolidate-undo-btn'),
                      label: 'Undo',
                      compact: true,
                      variant: SettingsButtonVariant.quiet,
                      onTap: _undoApplied,
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (_preview != null) ...[
            const SizedBox(height: 12),
            Container(
              key: const ValueKey<String>('kb-consolidate-report'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: colors.bgCanvas,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: colors.borderSubtle.withValues(alpha: 0.55),
                ),
              ),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  KnowledgeInspectorBadge(
                    label: 'Ops: ${_preview!.report.proposedOps.length}',
                    accent: colors.textSecondary,
                  ),
                  KnowledgeInspectorBadge(
                    label:
                        'New MOCs: ${_preview!.report.createdMocIds.length}',
                    accent: colors.accentPrimary,
                  ),
                  KnowledgeInspectorBadge(
                    label:
                        'Updated MOCs: ${_preview!.report.updatedMocIds.length}',
                    accent: colors.accentPrimary,
                  ),
                  KnowledgeInspectorBadge(
                    label:
                        'Attached: ${_preview!.report.attachedCardIds.length}',
                    accent: colors.textSecondary,
                  ),
                  KnowledgeInspectorBadge(
                    label:
                        'Pinned skipped: ${_preview!.report.skippedPinnedCardIds.length}',
                    accent: colors.accentSecondary,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
