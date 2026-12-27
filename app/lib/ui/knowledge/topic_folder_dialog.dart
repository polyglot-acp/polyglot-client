import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../knowledge/knowledge_service.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../features/settings/settings_primitives.dart';
import 'knowledge_ui_models.dart';

/// Calm Aerospace tonal modal for creating or editing a logical [TopicFolder]
/// (`ADR 0016` N5).
///
/// Configures folder display name, cross-session [FolderScope] (`isolated` vs
/// `personalMesh`), `radarEligible`, [RetentionState], `autoFile`, `userPinned`,
/// and canonical anchor tags through [KnowledgeService].
final class TopicFolderDialog extends StatefulWidget {
  const TopicFolderDialog._({
    required this.knowledgeService,
    this.existingFolder,
  });

  final KnowledgeService knowledgeService;
  final TopicFolder? existingFolder;

  bool get _isEdit => existingFolder != null;

  /// Opens the tonal `New Topic Folder` modal.
  static Future<TopicFolder?> showCreate(
    BuildContext context, {
    required KnowledgeService knowledgeService,
  }) => _show(
    context,
    dialog: TopicFolderDialog._(knowledgeService: knowledgeService),
  );

  /// Opens the tonal `Edit Topic Folder` modal for [folder].
  static Future<TopicFolder?> showEdit(
    BuildContext context, {
    required KnowledgeService knowledgeService,
    required TopicFolder folder,
  }) => _show(
    context,
    dialog: TopicFolderDialog._(
      knowledgeService: knowledgeService,
      existingFolder: folder,
    ),
  );

  static Future<TopicFolder?> _show(
    BuildContext context, {
    required TopicFolderDialog dialog,
  }) => showGeneralDialog<TopicFolder>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: Colors.black.withValues(alpha: 0.38),
    transitionDuration: PolyglotMotion.fast(context),
    pageBuilder: (_, _, _) => dialog,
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
  State<TopicFolderDialog> createState() => _TopicFolderDialogState();
}

final class _TopicFolderDialogState extends State<TopicFolderDialog> {
  late final TextEditingController _nameCtrl;
  final TextEditingController _tagInputCtrl = TextEditingController();
  final FocusNode _nameFocus = FocusNode();

  late FolderScope _scope;
  late RetentionState _retention;
  late bool _radarEligible;
  late bool _autoFile;
  late bool _userPinned;
  late List<String> _anchorTags;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingFolder;
    final tagsById = <String, TagEntry>{
      for (final t in widget.knowledgeService.store.listTags(includePruned: true))
        t.id: t,
    };
    if (existing != null) {
      _nameCtrl = TextEditingController(text: existing.name);
      _scope = existing.policy.scope;
      _retention = existing.isArchived
          ? RetentionState.archived
          : existing.policy.retention;
      _radarEligible = existing.policy.radarEligible;
      _autoFile = existing.policy.autoFile;
      _userPinned = existing.userPinned;
      _anchorTags = existing.anchorTags
          .map((id) => displayTagLabel(id, tagsById))
          .toList();
    } else {
      _nameCtrl = TextEditingController();
      _scope = FolderScope.personalMesh;
      _retention = RetentionState.active;
      _radarEligible = true;
      _autoFile = true;
      _userPinned = false;
      _anchorTags = <String>[];
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _nameFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _tagInputCtrl.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  bool get _canSubmit => _nameCtrl.text.trim().isNotEmpty;

  void _addAnchorTag(String raw) {
    final resolver = widget.knowledgeService.engine.aliasResolver;
    final resolvedId = resolver.resolveToCanonicalTagId(raw);
    if (resolvedId.isEmpty) return;
    final tagsById = <String, TagEntry>{
      for (final t in widget.knowledgeService.store.listTags(includePruned: true))
        t.id: t,
    };
    final label = displayTagLabel(resolvedId, tagsById);
    if (label.isEmpty || _anchorTags.contains(label)) {
      _tagInputCtrl.clear();
      return;
    }
    setState(() {
      _anchorTags.add(label);
      _tagInputCtrl.clear();
    });
  }

  void _submit() {
    if (!_canSubmit) {
      setState(() => _errorText = 'Please enter a short folder name.');
      return;
    }
    if (_tagInputCtrl.text.trim().isNotEmpty) {
      _addAnchorTag(_tagInputCtrl.text);
    }
    final outcome = KnowledgeUiActions.upsertFolder(
      service: widget.knowledgeService,
      existingFolderId: widget.existingFolder?.id,
      name: _nameCtrl.text.trim(),
      scope: _scope,
      retention: _retention,
      radarEligible: _scope == FolderScope.personalMesh && _radarEligible,
      autoFile: _autoFile,
      userPinned: _userPinned,
      anchorTags: _anchorTags,
    );
    if (!outcome.result.ok) {
      setState(
        () => _errorText =
            outcome.result.error ?? 'Could not save topic folder.',
      );
      return;
    }
    Navigator.of(context).pop(outcome.folder);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final existingTags = widget.knowledgeService.store.listTags(
      includePruned: false,
    );
    final suggestedTags = existingTags
        .where((t) => !_anchorTags.contains(t.canonicalName))
        .take(8)
        .toList(growable: false);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Focus(
        autofocus: true,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460, maxHeight: 620),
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
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 14, 12, 10),
                      child: Row(
                        children: [
                          Icon(
                            Icons.folder_outlined,
                            size: 16,
                            color: colors.accentPrimary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              widget._isEdit
                                  ? 'Edit Topic Folder'
                                  : 'New Topic Folder',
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
                        padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _FieldLabel('Folder name'),
                            const SizedBox(height: 6),
                            _DialogTextField(
                              key: const ValueKey<String>(
                                'topic-folder-name-input',
                              ),
                              controller: _nameCtrl,
                              focusNode: _nameFocus,
                              hintText: 'e.g. Health, Architecture, Travel',
                              onChanged: (_) => setState(() {
                                _errorText = null;
                              }),
                              onSubmitted: (_) => _submit(),
                            ),
                            const SizedBox(height: 14),
                            _FieldLabel('Context scope'),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(
                                  child: _ScopeOptionCard(
                                    key: const ValueKey<String>(
                                      'topic-folder-scope-isolated',
                                    ),
                                    title: 'Isolated',
                                    subtitle:
                                        'Zero cross-topic radar sharing.',
                                    icon: Icons.lock_outline_rounded,
                                    selected: _scope == FolderScope.isolated,
                                    onTap: () => setState(() {
                                      _scope = FolderScope.isolated;
                                      _radarEligible = false;
                                    }),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: _ScopeOptionCard(
                                    key: const ValueKey<String>(
                                      'topic-folder-scope-mesh',
                                    ),
                                    title: 'Personal Mesh',
                                    subtitle:
                                        'Share 1-line digests across nodes.',
                                    icon: Icons.hub_outlined,
                                    selected:
                                        _scope == FolderScope.personalMesh,
                                    onTap: () => setState(() {
                                      _scope = FolderScope.personalMesh;
                                      _radarEligible = true;
                                    }),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            _FieldLabel('Retention'),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                for (final tier in RetentionState.values)
                                  Expanded(
                                    child: Padding(
                                      padding: EdgeInsets.only(
                                        right: tier == RetentionState.archived
                                            ? 0
                                            : 6,
                                      ),
                                      child: _RetentionOptionChip(
                                        key: ValueKey<String>(
                                          'topic-folder-retention-${tier.wireValue}',
                                        ),
                                        label: switch (tier) {
                                          RetentionState.active => 'Active',
                                          RetentionState.parked => 'Parked',
                                          RetentionState.archived => 'Archived',
                                        },
                                        selected: _retention == tier,
                                        onTap: () => setState(() {
                                          _retention = tier;
                                        }),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            if (_retention == RetentionState.archived) ...[
                              const SizedBox(height: 6),
                              Text(
                                'Archiving hides the folder from default views without deleting any sessions.',
                                style: PolyglotTypography.uiLabel(
                                  colors.textMuted,
                                  size: 11,
                                  weight: FontWeight.w400,
                                ),
                              ),
                            ],
                            const SizedBox(height: 14),
                            _PolicyToggleRow(
                              key: const ValueKey<String>(
                                'topic-folder-radar-toggle',
                              ),
                              label: 'Include in Active Context Radar',
                              subtitle: _scope == FolderScope.isolated
                                  ? 'Switch scope to Personal Mesh to enable radar sharing.'
                                  : 'Allow 1-line summaries in cross-node radar briefings.',
                              value:
                                  _scope == FolderScope.personalMesh &&
                                  _radarEligible,
                              enabled: _scope == FolderScope.personalMesh,
                              onChanged: (v) =>
                                  setState(() => _radarEligible = v),
                            ),
                            const SizedBox(height: 8),
                            _PolicyToggleRow(
                              key: const ValueKey<String>(
                                'topic-folder-autofile-toggle',
                              ),
                              label: 'Allow agent auto-filing',
                              subtitle:
                                  'Agents may file matching sessions into this folder.',
                              value: _autoFile,
                              onChanged: (v) => setState(() => _autoFile = v),
                            ),
                            const SizedBox(height: 8),
                            _PolicyToggleRow(
                              key: const ValueKey<String>(
                                'topic-folder-pin-toggle',
                              ),
                              label: 'Pin folder structure',
                              subtitle:
                                  'Prevents automated compaction from renaming or archiving.',
                              value: _userPinned,
                              onChanged: (v) => setState(() => _userPinned = v),
                            ),
                            const SizedBox(height: 14),
                            _FieldLabel('Anchor tags'),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(
                                  child: _DialogTextField(
                                    key: const ValueKey<String>(
                                      'topic-folder-anchor-tag-input',
                                    ),
                                    controller: _tagInputCtrl,
                                    hintText: 'Add tag (e.g. fitness, release)',
                                    onSubmitted: _addAnchorTag,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                SettingsButton(
                                  key: const ValueKey<String>(
                                    'topic-folder-add-anchor-tag',
                                  ),
                                  label: 'Add',
                                  compact: true,
                                  onTap: () =>
                                      _addAnchorTag(_tagInputCtrl.text),
                                ),
                              ],
                            ),
                            if (_anchorTags.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final tag in _anchorTags)
                                    _RemovableTagChip(
                                      label: tag,
                                      onRemove: widget._isEdit &&
                                              widget.existingFolder!.anchorTags
                                                  .any(
                                                    (id) =>
                                                        normalizeTagName(id) ==
                                                        normalizeTagName(tag),
                                                  )
                                          ? null
                                          : () => setState(() {
                                                _anchorTags.remove(tag);
                                              }),
                                    ),
                                ],
                              ),
                            ],
                            if (suggestedTags.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 5,
                                runSpacing: 5,
                                children: [
                                  for (final tag in suggestedTags)
                                    _SuggestTagChip(
                                      label: tag.canonicalName,
                                      onTap: () =>
                                          _addAnchorTag(tag.canonicalName),
                                    ),
                                ],
                              ),
                            ],
                            if (_errorText != null) ...[
                              const SizedBox(height: 10),
                              Text(
                                _errorText!,
                                style: PolyglotTypography.uiLabel(
                                  colors.statusDanger,
                                  size: 11.5,
                                  weight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    Divider(
                      height: 1,
                      color: colors.borderSubtle.withValues(alpha: 0.45),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          SettingsButton(
                            label: 'Cancel',
                            variant: SettingsButtonVariant.quiet,
                            onTap: () => Navigator.of(context).pop(),
                          ),
                          const SizedBox(width: 8),
                          SettingsButton(
                            key: const ValueKey<String>(
                              'topic-folder-submit-btn',
                            ),
                            label: widget._isEdit
                                ? 'Save Folder'
                                : 'Create Folder',
                            variant: SettingsButtonVariant.primary,
                            onTap: _canSubmit ? _submit : null,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: PolyglotTypography.uiLabel(
        context.colors.textSecondary,
        size: 11.5,
        weight: FontWeight.w600,
      ),
    );
  }
}

final class _DialogTextField extends StatelessWidget {
  const _DialogTextField({
    super.key,
    required this.controller,
    required this.hintText,
    this.focusNode,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String hintText;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: colors.borderSubtle.withValues(alpha: 0.72),
        ),
      ),
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        style: PolyglotTypography.uiLabel(
          colors.textPrimary,
          size: 12.5,
          weight: FontWeight.w400,
        ),
        decoration: InputDecoration(
          isDense: true,
          border: InputBorder.none,
          contentPadding: EdgeInsets.zero,
          hintText: hintText,
          hintStyle: PolyglotTypography.uiLabel(
            colors.textMuted,
            size: 12,
            weight: FontWeight.w400,
          ),
        ),
      ),
    );
  }
}

final class _ScopeOptionCard extends StatelessWidget {
  const _ScopeOptionCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: selected
                ? colors.bgAccentSubtle.withValues(alpha: 0.55)
                : colors.bgElevated,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: selected
                  ? colors.accentPrimary.withValues(alpha: 0.7)
                  : colors.borderSubtle.withValues(alpha: 0.55),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    icon,
                    size: 13.5,
                    color: selected
                        ? colors.accentPrimary
                        : colors.textSecondary,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        selected ? colors.textPrimary : colors.textSecondary,
                        size: 12,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 10.5,
                  weight: FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _RetentionOptionChip extends StatelessWidget {
  const _RetentionOptionChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? colors.bgAccentSubtle.withValues(alpha: 0.55)
                : colors.bgElevated,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: selected
                  ? colors.accentPrimary.withValues(alpha: 0.7)
                  : colors.borderSubtle.withValues(alpha: 0.55),
            ),
          ),
          child: Text(
            label,
            style: PolyglotTypography.uiLabel(
              selected ? colors.textPrimary : colors.textSecondary,
              size: 11.5,
              weight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

final class _PolicyToggleRow extends StatelessWidget {
  const _PolicyToggleRow({
    super.key,
    required this.label,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final String label;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Opacity(
      opacity: enabled ? 1.0 : 0.55,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12,
                    weight: FontWeight.w500,
                  ),
                ),
                Text(
                  subtitle,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 10.5,
                    weight: FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Switch.adaptive(
            value: value,
            onChanged: enabled ? onChanged : null,
          ),
        ],
      ),
    );
  }
}

final class _RemovableTagChip extends StatelessWidget {
  const _RemovableTagChip({required this.label, this.onRemove});

  final String label;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: colors.bgAccentSubtle.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '#$label',
            style: PolyglotTypography.monoBadge(
              colors.accentPrimary,
              size: 10.5,
            ),
          ),
          if (onRemove != null) ...[
            const SizedBox(width: 4),
            GestureDetector(
              onTap: onRemove,
              child: Icon(
                PolyglotIcons.close,
                size: 11,
                color: colors.accentPrimary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

final class _SuggestTagChip extends StatelessWidget {
  const _SuggestTagChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.55),
            ),
          ),
          child: Text(
            '+ $label',
            style: PolyglotTypography.monoBadge(
              colors.textSecondary,
              size: 10,
            ),
          ),
        ),
      ),
    );
  }
}
