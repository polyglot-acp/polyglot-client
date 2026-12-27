import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../knowledge/knowledge_service.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../features/settings/settings_primitives.dart';
import 'knowledge_ui_models.dart';
import 'topic_folder_dialog.dart';

/// Compact, non-chat session curation pill rendered in the desktop title bar
/// or inline inside knowledge sidebar rows (`ADR 0016` N5).
///
/// Reacts strictly to [KnowledgeService] notifications (zero timers/polling).
/// Shows the current topic folder (or `Unfiled`), `userPinned` lock glyph,
/// and up to 2 canonical tag chips. Tapping opens [SessionCurationPopover].
final class SessionCurationPill extends StatefulWidget {
  const SessionCurationPill({
    super.key,
    required this.knowledgeService,
    required this.sessionId,
    this.nodeId,
    this.sessionTitle,
    this.compact = false,
  });

  final KnowledgeService knowledgeService;
  final String sessionId;
  final String? nodeId;
  final String? sessionTitle;
  final bool compact;

  @override
  State<SessionCurationPill> createState() => _SessionCurationPillState();
}

final class _SessionCurationPillState extends State<SessionCurationPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ListenableBuilder(
      listenable: widget.knowledgeService,
      builder: (context, _) {
        final overlay = widget.knowledgeService.findOverlayForSession(
          widget.sessionId,
          nodeId: widget.nodeId,
        );
        final folder = overlay?.folderId != null
            ? widget.knowledgeService.store.getFolder(overlay!.folderId!)
            : null;
        final tagsById = <String, TagEntry>{
          for (final t in widget.knowledgeService.store.listTags(
            includePruned: true,
          ))
            t.id: t,
        };
        final tagLabels = (overlay?.topicTags ?? const <String>[])
            .map((id) => displayTagLabel(id, tagsById))
            .toList(growable: false);
        final isPinned = overlay?.userPinned ?? false;
        final isFiled = folder != null;
        final folderLabel = folder?.name ?? 'Unfiled';
        final maxVisibleTags = widget.compact ? 1 : 2;
        final visibleTags = tagLabels.take(maxVisibleTags).toList();
        final overflowCount = tagLabels.length - visibleTags.length;

        final radius = BorderRadius.circular(widget.compact ? 6 : 999);
        final bg = _hovered
            ? colors.bgHover
            : (isFiled
                  ? colors.bgAccentSubtle.withValues(
                      alpha: context.isDark ? 0.52 : 0.65,
                    )
                  : colors.bgElevated.withValues(alpha: 0.76));
        final fg = isFiled ? colors.accentPrimary : colors.textSecondary;

        return Tooltip(
          message: isFiled
              ? 'Topic: $folderLabel — click to curate'
              : 'Unfiled session — click to file or tag',
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: GestureDetector(
              key: ValueKey<String>('curation-pill-${widget.sessionId}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => unawaited(
                SessionCurationPopover.show(
                  context,
                  knowledgeService: widget.knowledgeService,
                  sessionId: widget.sessionId,
                  nodeId: widget.nodeId,
                  sessionTitle: widget.sessionTitle,
                ),
              ),
              child: AnimatedContainer(
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                padding: EdgeInsets.symmetric(
                  horizontal: widget.compact ? 6 : 8.5,
                  vertical: widget.compact ? 2.5 : 4,
                ),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: radius,
                  border: Border.all(
                    color: isFiled
                        ? colors.accentPrimary.withValues(alpha: 0.28)
                        : colors.borderSubtle.withValues(alpha: 0.55),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isPinned
                          ? Icons.lock_rounded
                          : (isFiled
                                ? Icons.folder_outlined
                                : Icons.inbox_outlined),
                      size: widget.compact ? 11 : 12,
                      color: isPinned ? colors.accentSecondary : fg,
                    ),
                    const SizedBox(width: 4.5),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: widget.compact ? 86 : 112,
                      ),
                      child: Text(
                        folderLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          fg,
                          size: widget.compact ? 10 : 11,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ),
                    for (final tag in visibleTags) ...[
                      const SizedBox(width: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: colors.bgCanvas.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '#$tag',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.monoBadge(
                            colors.textSecondary,
                            size: widget.compact ? 9 : 9.5,
                          ),
                        ),
                      ),
                    ],
                    if (overflowCount > 0) ...[
                      const SizedBox(width: 3),
                      Text(
                        '+$overflowCount',
                        style: PolyglotTypography.monoBadge(
                          colors.textMuted,
                          size: 9.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Lightweight tonal filing & curation popover allowing the user to assign a
/// [TopicFolder], toggle `userPinned`, attach canonical tags (`<= 5` with
/// transparent alias folding), and edit the 1-line `digestSummary`.
final class SessionCurationPopover extends StatefulWidget {
  const SessionCurationPopover._({
    required this.knowledgeService,
    required this.sessionId,
    this.nodeId,
    this.sessionTitle,
  });

  final KnowledgeService knowledgeService;
  final String sessionId;
  final String? nodeId;
  final String? sessionTitle;

  /// Opens the lightweight session curation popover.
  static Future<bool?> show(
    BuildContext context, {
    required KnowledgeService knowledgeService,
    required String sessionId,
    String? nodeId,
    String? sessionTitle,
  }) => showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: Colors.black.withValues(alpha: 0.34),
    transitionDuration: PolyglotMotion.fast(context),
    pageBuilder: (_, _, _) => SessionCurationPopover._(
      knowledgeService: knowledgeService,
      sessionId: sessionId,
      nodeId: nodeId,
      sessionTitle: sessionTitle,
    ),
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
  State<SessionCurationPopover> createState() => _SessionCurationPopoverState();
}

final class _SessionCurationPopoverState extends State<SessionCurationPopover> {
  late final TextEditingController _digestCtrl;
  final TextEditingController _tagInputCtrl = TextEditingController();

  String? _selectedFolderId;
  late bool _userPinned;
  late List<String> _selectedTagIds;
  String? _tagFeedback;

  @override
  void initState() {
    super.initState();
    final existing = widget.knowledgeService.findOverlayForSession(
      widget.sessionId,
      nodeId: widget.nodeId,
    );
    _selectedFolderId = existing?.folderId;
    _userPinned = existing?.userPinned ?? false;
    _selectedTagIds = List<String>.of(
      existing?.topicTags ?? const <String>[],
    );
    _digestCtrl = TextEditingController(text: existing?.digestSummary ?? '');
  }

  @override
  void dispose() {
    _digestCtrl.dispose();
    _tagInputCtrl.dispose();
    super.dispose();
  }

  void _toggleTagId(String canonicalTagId) {
    setState(() {
      _tagFeedback = null;
      if (_selectedTagIds.contains(canonicalTagId)) {
        _selectedTagIds.remove(canonicalTagId);
      } else if (_selectedTagIds.length < KnowledgeGuardrails.maxTagsPerItem) {
        _selectedTagIds.add(canonicalTagId);
      } else {
        _tagFeedback =
            'Maximum ${KnowledgeGuardrails.maxTagsPerItem} tags per session.';
      }
    });
  }

  void _addCustomOrAliasTag(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    final resolver = widget.knowledgeService.engine.aliasResolver;
    final resolvedId = resolver.resolveToCanonicalTagId(trimmed);
    if (resolvedId.isEmpty) return;
    setState(() {
      _tagFeedback = null;
      if (_selectedTagIds.contains(resolvedId)) {
        _tagInputCtrl.clear();
        return;
      }
      if (_selectedTagIds.length >= KnowledgeGuardrails.maxTagsPerItem) {
        _tagFeedback =
            'Maximum ${KnowledgeGuardrails.maxTagsPerItem} tags per session.';
        return;
      }
      _selectedTagIds.add(resolvedId);
      _tagInputCtrl.clear();
    });
  }

  Future<void> _createNewFolderInline() async {
    final created = await TopicFolderDialog.showCreate(
      context,
      knowledgeService: widget.knowledgeService,
    );
    if (created != null && mounted) {
      setState(() => _selectedFolderId = created.id);
    }
  }

  void _save() {
    if (_tagInputCtrl.text.trim().isNotEmpty) {
      _addCustomOrAliasTag(_tagInputCtrl.text);
    }
    KnowledgeUiActions.fileSession(
      service: widget.knowledgeService,
      sessionId: widget.sessionId,
      nodeId: widget.nodeId,
      folderId: _selectedFolderId,
      tags: _selectedTagIds,
      digestSummary: _digestCtrl.text,
      userPinned: _userPinned,
    );
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final store = widget.knowledgeService.store;
    final folders = store.listFolders(includeArchived: false);
    final activeTags = store.listTags(includePruned: false);
    final tagsById = <String, TagEntry>{
      for (final t in store.listTags(includePruned: true)) t.id: t,
    };
    final title = (widget.sessionTitle?.trim().isNotEmpty ?? false)
        ? widget.sessionTitle!.trim()
        : 'Curate Session';

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(false),
      },
      child: Focus(
        autofocus: true,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440, maxHeight: 590),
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
                      padding: const EdgeInsets.fromLTRB(16, 13, 12, 10),
                      child: Row(
                        children: [
                          Icon(
                            Icons.bookmarks_outlined,
                            size: 15.5,
                            color: colors.accentPrimary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 13.5,
                                weight: FontWeight.w600,
                              ),
                            ),
                          ),
                          SettingsIconButton(
                            icon: PolyglotIcons.close,
                            compact: true,
                            tooltip: 'Close',
                            onTap: () => Navigator.of(context).pop(false),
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
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Topic folder',
                                    style: PolyglotTypography.uiLabel(
                                      colors.textSecondary,
                                      size: 11.5,
                                      weight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                SettingsButton(
                                  key: const ValueKey<String>(
                                    'curation-new-folder-btn',
                                  ),
                                  label: 'New folder',
                                  icon: Icons.add_rounded,
                                  variant: SettingsButtonVariant.quiet,
                                  compact: true,
                                  onTap: () => unawaited(
                                    _createNewFolderInline(),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                _FolderChoicePill(
                                  key: const ValueKey<String>(
                                    'curation-folder-__inbox__',
                                  ),
                                  label: 'Inbox (Unfiled)',
                                  icon: Icons.inbox_outlined,
                                  selected: _selectedFolderId == null ||
                                      _selectedFolderId!.isEmpty,
                                  onTap: () =>
                                      setState(() => _selectedFolderId = null),
                                ),
                                for (final folder in folders)
                                  _FolderChoicePill(
                                    key: ValueKey<String>(
                                      'curation-folder-${folder.id}',
                                    ),
                                    label: folder.name,
                                    icon: folder.policy.scope ==
                                            FolderScope.personalMesh
                                        ? Icons.hub_outlined
                                        : Icons.lock_outline_rounded,
                                    selected: _selectedFolderId == folder.id,
                                    onTap: () => setState(
                                      () => _selectedFolderId = folder.id,
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Pin filing',
                                        style: PolyglotTypography.uiLabel(
                                          colors.textPrimary,
                                          size: 12,
                                          weight: FontWeight.w500,
                                        ),
                                      ),
                                      Text(
                                        'Lock folder assignment against automated agent re-filing.',
                                        style: PolyglotTypography.uiLabel(
                                          colors.textMuted,
                                          size: 10.5,
                                          weight: FontWeight.w400,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Switch.adaptive(
                                  key: const ValueKey<String>(
                                    'curation-pin-switch',
                                  ),
                                  value: _userPinned,
                                  onChanged: (v) =>
                                      setState(() => _userPinned = v),
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Canonical tags',
                                    style: PolyglotTypography.uiLabel(
                                      colors.textSecondary,
                                      size: 11.5,
                                      weight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Text(
                                  '${_selectedTagIds.length}/${KnowledgeGuardrails.maxTagsPerItem}',
                                  style: PolyglotTypography.monoBadge(
                                    colors.textMuted,
                                    size: 10.5,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.bgCanvas,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: colors.borderSubtle.withValues(
                                          alpha: 0.72,
                                        ),
                                      ),
                                    ),
                                    child: TextField(
                                      key: const ValueKey<String>(
                                        'curation-tag-input',
                                      ),
                                      controller: _tagInputCtrl,
                                      onSubmitted: _addCustomOrAliasTag,
                                      style: PolyglotTypography.uiLabel(
                                        colors.textPrimary,
                                        size: 12,
                                        weight: FontWeight.w400,
                                      ),
                                      decoration: InputDecoration(
                                        isDense: true,
                                        border: InputBorder.none,
                                        contentPadding: EdgeInsets.zero,
                                        hintText:
                                            'Add tag (aliases fold automatically)',
                                        hintStyle: PolyglotTypography.uiLabel(
                                          colors.textMuted,
                                          size: 11.5,
                                          weight: FontWeight.w400,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                SettingsButton(
                                  key: const ValueKey<String>(
                                    'curation-add-tag-btn',
                                  ),
                                  label: 'Add',
                                  compact: true,
                                  onTap: () =>
                                      _addCustomOrAliasTag(_tagInputCtrl.text),
                                ),
                              ],
                            ),
                            if (_selectedTagIds.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 5,
                                runSpacing: 5,
                                children: [
                                  for (final tagId in _selectedTagIds)
                                    _TagTogglePill(
                                      label: displayTagLabel(tagId, tagsById),
                                      selected: true,
                                      onTap: () => _toggleTagId(tagId),
                                    ),
                                ],
                              ),
                            ],
                            if (activeTags.any(
                              (t) => !_selectedTagIds.contains(t.id),
                            )) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 5,
                                runSpacing: 5,
                                children: [
                                  for (final tag in activeTags
                                      .where(
                                        (t) => !_selectedTagIds.contains(t.id),
                                      )
                                      .take(12))
                                    _TagTogglePill(
                                      label: tag.canonicalName,
                                      selected: false,
                                      onTap: () => _toggleTagId(tag.id),
                                    ),
                                ],
                              ),
                            ],
                            if (_tagFeedback != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                _tagFeedback!,
                                style: PolyglotTypography.uiLabel(
                                  colors.accentSecondary,
                                  size: 11,
                                  weight: FontWeight.w500,
                                ),
                              ),
                            ],
                            const SizedBox(height: 14),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '1-line digest summary',
                                    style: PolyglotTypography.uiLabel(
                                      colors.textSecondary,
                                      size: 11.5,
                                      weight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Text(
                                  '${_digestCtrl.text.trim().length}/${KnowledgeGuardrails.maxDigestSummaryChars}',
                                  style: PolyglotTypography.monoBadge(
                                    colors.textMuted,
                                    size: 10,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color: colors.bgCanvas,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: colors.borderSubtle.withValues(
                                    alpha: 0.72,
                                  ),
                                ),
                              ),
                              child: TextField(
                                key: const ValueKey<String>(
                                  'curation-digest-input',
                                ),
                                controller: _digestCtrl,
                                maxLines: 2,
                                maxLength:
                                    KnowledgeGuardrails.maxDigestSummaryChars,
                                onChanged: (_) => setState(() {}),
                                style: PolyglotTypography.uiLabel(
                                  colors.textPrimary,
                                  size: 12,
                                  weight: FontWeight.w400,
                                ),
                                decoration: InputDecoration(
                                  isDense: true,
                                  counterText: '',
                                  border: InputBorder.none,
                                  contentPadding: EdgeInsets.zero,
                                  hintText:
                                      'Concise takeaway for folders & Active Context Radar',
                                  hintStyle: PolyglotTypography.uiLabel(
                                    colors.textMuted,
                                    size: 11.5,
                                    weight: FontWeight.w400,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Divider(
                      height: 1,
                      color: colors.borderSubtle.withValues(alpha: 0.45),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          SettingsButton(
                            label: 'Cancel',
                            variant: SettingsButtonVariant.quiet,
                            onTap: () => Navigator.of(context).pop(false),
                          ),
                          const SizedBox(width: 8),
                          SettingsButton(
                            key: const ValueKey<String>('curation-save-btn'),
                            label: 'Save',
                            variant: SettingsButtonVariant.primary,
                            onTap: _save,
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

final class _FolderChoicePill extends StatelessWidget {
  const _FolderChoicePill({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5.5),
          decoration: BoxDecoration(
            color: selected
                ? colors.bgAccentSubtle.withValues(alpha: 0.65)
                : colors.bgElevated,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected
                  ? colors.accentPrimary.withValues(alpha: 0.72)
                  : colors.borderSubtle.withValues(alpha: 0.55),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 12,
                color: selected ? colors.accentPrimary : colors.textMuted,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: PolyglotTypography.uiLabel(
                  selected ? colors.textPrimary : colors.textSecondary,
                  size: 11.5,
                  weight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _TagTogglePill extends StatelessWidget {
  const _TagTogglePill({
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
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
          decoration: BoxDecoration(
            color: selected
                ? colors.bgAccentSubtle.withValues(alpha: 0.7)
                : colors.bgElevated,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? colors.accentPrimary.withValues(alpha: 0.6)
                  : colors.borderSubtle.withValues(alpha: 0.5),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                selected ? '#$label' : '+ $label',
                style: PolyglotTypography.monoBadge(
                  selected ? colors.accentPrimary : colors.textSecondary,
                  size: 10.5,
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 4),
                Icon(
                  PolyglotIcons.close,
                  size: 10.5,
                  color: colors.accentPrimary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
