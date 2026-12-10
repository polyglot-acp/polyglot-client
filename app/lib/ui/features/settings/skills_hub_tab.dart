import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/skills_registry.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import 'settings_primitives.dart';

/// Calm tonal `Settings -> Skills` tab managing Polyglot's centralized
/// cross-provider Skills Hub (`~/.polyglot/skills`, `<workspace>/.agents/skills`,
/// and opt-in federated provider skill discovery with 3-tier Compat Layer).
final class SkillsHubTab extends StatefulWidget {
  const SkillsHubTab({
    super.key,
    required this.skillsRegistry,
    required this.settingsService,
    this.workingDirectory,
    this.onPreviewSkill,
  });

  final SkillsRegistry skillsRegistry;
  final SettingsService settingsService;
  final String? workingDirectory;
  final ValueChanged<PolyglotSkill>? onPreviewSkill;

  @override
  State<SkillsHubTab> createState() => _SkillsHubTabState();
}

final class _SkillsHubTabState extends State<SkillsHubTab> {
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _slugCtrl = TextEditingController();
  final TextEditingController _descCtrl = TextEditingController();
  final TextEditingController _bodyCtrl = TextEditingController();

  bool _creating = false;
  bool _syncingNative = false;
  bool _workspaceScoped = false;
  String? _statusMessage;
  late Listenable _mergedListenable;

  @override
  void initState() {
    super.initState();
    _mergedListenable = Listenable.merge([
      widget.skillsRegistry,
      widget.settingsService,
    ]);
  }

  @override
  void didUpdateWidget(covariant SkillsHubTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.skillsRegistry != widget.skillsRegistry ||
        oldWidget.settingsService != widget.settingsService) {
      _mergedListenable = Listenable.merge([
        widget.skillsRegistry,
        widget.settingsService,
      ]);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _slugCtrl.dispose();
    _descCtrl.dispose();
    _bodyCtrl.dispose();
    super.dispose();
  }

  Future<void> _rescan() async {
    await widget.skillsRegistry.refresh(
      workspacePath: widget.workingDirectory,
      disabledSourceIds: widget.settingsService.settings.disabledSkillSources
          .toSet(),
    );
  }

  Future<void> _toggleSource(SkillSource source, bool enabled) async {
    await widget.settingsService.setSkillSourceEnabled(source.id, enabled);
    final disabled = widget.settingsService.settings.disabledSkillSources
        .toSet();
    if (widget.settingsService.settings.syncHubSkillsToProviders) {
      await widget.skillsRegistry.syncHubSkillsToNativeDirs(
        disabledSourceIds: disabled,
        refreshAfter: false,
      );
    }
    unawaited(
      widget.skillsRegistry.refresh(
        workspacePath: widget.workingDirectory,
        disabledSourceIds: disabled,
        force: true,
      ),
    );
  }

  Future<void> _toggleNativeSync(bool enabled) async {
    if (_syncingNative) return;
    setState(() {
      _syncingNative = true;
      _statusMessage = null;
    });
    try {
      await widget.settingsService.setSyncHubSkillsToProviders(enabled);
      if (enabled) {
        final report = await widget.skillsRegistry.syncHubSkillsToNativeDirs(
          disabledSourceIds: widget
              .settingsService
              .settings
              .disabledSkillSources
              .toSet(),
        );
        if (!mounted) return;
        final l10n = context.l10n;
        setState(() {
          _statusMessage = report.skippedExistingCount > 0
              ? l10n.skillsHubNoticeSyncedWithSkips(
                  report.syncedCount,
                  report.targetRoots.length,
                  report.skippedExistingCount,
                )
              : l10n.skillsHubNoticeSynced(
                  report.syncedCount,
                  report.targetRoots.length,
                );
        });
      } else {
        final removed = await widget.skillsRegistry
            .removeNativeSyncProjections();
        if (!mounted) return;
        setState(() {
          _statusMessage = context.l10n.skillsHubNoticeSyncRemoved(removed);
        });
      }
    } finally {
      if (mounted) {
        setState(() => _syncingNative = false);
      }
    }
  }

  Future<void> _syncNow() async {
    if (_syncingNative) return;
    setState(() {
      _syncingNative = true;
      _statusMessage = null;
    });
    try {
      final report = await widget.skillsRegistry.syncHubSkillsToNativeDirs(
        disabledSourceIds: widget.settingsService.settings.disabledSkillSources
            .toSet(),
      );
      if (!mounted) return;
      final l10n = context.l10n;
      setState(() {
        _statusMessage = report.skippedExistingCount > 0
            ? l10n.skillsHubNoticeSyncedWithSkips(
                report.syncedCount,
                report.targetRoots.length,
                report.skippedExistingCount,
              )
            : l10n.skillsHubNoticeSynced(
                report.syncedCount,
                report.targetRoots.length,
              );
      });
    } finally {
      if (mounted) {
        setState(() => _syncingNative = false);
      }
    }
  }

  Future<void> _createSkill() async {
    final l10n = context.l10n;
    final slug = _slugCtrl.text.trim();
    if (slug.isEmpty) {
      setState(() => _statusMessage = l10n.skillsHubErrEmptySlug);
      return;
    }
    try {
      final settings = widget.settingsService.settings;
      final created = await widget.skillsRegistry.createSkill(
        rawSlug: slug,
        description: _descCtrl.text.trim().isNotEmpty
            ? _descCtrl.text.trim()
            : l10n.skillsHubDefaultDesc,
        instructions: _bodyCtrl.text.trim().isNotEmpty
            ? _bodyCtrl.text.trim()
            : l10n.skillsHubDefaultInstructions,
        workspaceScoped: _workspaceScoped,
        workspacePath: widget.workingDirectory,
        syncToNativeProviders: settings.syncHubSkillsToProviders,
        disabledSourceIds: settings.disabledSkillSources.toSet(),
      );
      if (!mounted) return;
      _slugCtrl.clear();
      _descCtrl.clear();
      _bodyCtrl.clear();
      setState(() {
        _creating = false;
        _statusMessage = l10n.skillsHubNoticeCreated(
          created.slug,
          created.source.label,
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = l10n.skillsHubNoticeCreateFailed('$e'));
    }
  }

  Future<void> _promoteSkill(PolyglotSkill skill) async {
    final settings = widget.settingsService.settings;
    await widget.skillsRegistry.promoteToHub(
      skill,
      syncToNativeProviders: settings.syncHubSkillsToProviders,
      disabledSourceIds: settings.disabledSkillSources.toSet(),
    );
    if (!mounted) return;
    setState(() {
      _statusMessage = context.l10n.skillsHubNoticePromoted(skill.slug);
    });
  }

  Future<void> _deleteSkill(PolyglotSkill skill) async {
    final removed = await widget.skillsRegistry.deleteEditableSkill(skill);
    if (!mounted || !removed) return;
    setState(() {
      _statusMessage = context.l10n.skillsHubNoticeRemoved(
        skill.slug,
        skill.source.label,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;

    return ListenableBuilder(
      listenable: _mergedListenable,
      builder: (context, _) {
        final disabled = widget.settingsService.settings.disabledSkillSources
            .toSet();
        final allSkills = widget.skillsRegistry.skills;
        final query = _searchCtrl.text.trim().toLowerCase();
        final filtered = query.isEmpty
            ? allSkills
            : allSkills
                  .where(
                    (s) =>
                        s.slug.toLowerCase().contains(query) ||
                        s.name.toLowerCase().contains(query) ||
                        s.description.toLowerCase().contains(query) ||
                        s.source.label.toLowerCase().contains(query),
                  )
                  .toList(growable: false);

        const federatedSources = <SkillSource>[
          SkillSource.antigravity,
          SkillSource.codex,
          SkillSource.grok,
          SkillSource.claude,
          SkillSource.agentsShared,
        ];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Top section header + actions
            Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          l10n.skillsHubHeading,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 10.5,
                            weight: FontWeight.w600,
                          ).copyWith(letterSpacing: 0.7),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: colors.bgSubtle,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          '${allSkills.length}',
                          style: PolyglotTypography.mono(
                            colors.textMuted,
                            size: 10,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                PolyglotChip(
                  onTap: () => unawaited(_rescan()),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  borderRadius: 6,
                  backgroundColor: colors.bgSubtle,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        PolyglotIcons.refresh,
                        size: 12,
                        color: colors.textSecondary,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        widget.skillsRegistry.isLoading
                            ? l10n.commonScanning
                            : l10n.skillsHubRescan,
                        style: PolyglotTypography.uiLabel(
                          colors.textSecondary,
                          size: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                PolyglotChip(
                  onTap: () => setState(() {
                    _creating = !_creating;
                    _statusMessage = null;
                  }),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  borderRadius: 6,
                  backgroundColor: _creating
                      ? colors.bgHover
                      : colors.bgAccentSubtle,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _creating ? PolyglotIcons.close : PolyglotIcons.newSession,
                        size: 12,
                        color: _creating
                            ? colors.textSecondary
                            : colors.accentPrimary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _creating ? l10n.commonCancel : l10n.skillsHubNewSkill,
                        style: PolyglotTypography.uiLabel(
                          _creating
                              ? colors.textSecondary
                              : colors.accentPrimary,
                          size: 11,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              l10n.skillsHubDesc,
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 11.5,
                weight: FontWeight.w400,
              ),
            ),

            if (_statusMessage != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: colors.statusOkSubtle,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(
                      PolyglotIcons.check,
                      size: 13,
                      color: colors.statusOk,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        _statusMessage!,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 11.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // Optional inline Create Skill panel
            if (_creating) ...[
              const SizedBox(height: 12),
              _buildCreateCard(colors, l10n),
            ],

            // Federated sources toggles
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: colors.bgSubtle,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.skillsHubSourcesHeading,
                    style: PolyglotTypography.mono(
                      colors.textMuted,
                      size: 9.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final src in federatedSources)
                        _SourceTogglePill(
                          label: src.label,
                          enabled: !disabled.contains(src.id),
                          onTap: () => unawaited(
                            _toggleSource(src, disabled.contains(src.id)),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),

            // Opt-in Native Auto-Discovery Sync card
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: colors.bgSubtle,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.skillsHubNativeSyncHeading,
                          style: PolyglotTypography.mono(
                            colors.textMuted,
                            size: 9.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (widget
                          .settingsService
                          .settings
                          .syncHubSkillsToProviders) ...[
                        PolyglotChip(
                          onTap: _syncingNative
                              ? null
                              : () => unawaited(_syncNow()),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          borderRadius: 6,
                          backgroundColor: colors.bgElevated,
                          child: Text(
                            l10n.skillsHubSyncNow,
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 10.5,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      SettingsToggleSwitch(
                        value: widget
                            .settingsService
                            .settings
                            .syncHubSkillsToProviders,
                        onChanged: _syncingNative
                            ? null
                            : (next) => unawaited(_toggleNativeSync(next)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    l10n.skillsHubNativeSyncTitle,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12,
                      weight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l10n.skillsHubNativeSyncDesc,
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 11,
                      weight: FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),

            // Search box
            const SizedBox(height: 12),
            Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: colors.bgSubtle,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: colors.borderSubtle.withValues(alpha: 0.7),
                ),
              ),
              child: Row(
                children: [
                  Icon(PolyglotIcons.search, size: 14, color: colors.textMuted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (_) => setState(() {}),
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12,
                        weight: FontWeight.w400,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        hintText: l10n.skillsHubFilterHint,
                        hintStyle: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 12,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
                  if (_searchCtrl.text.isNotEmpty)
                    PolyglotIconButton(
                      icon: PolyglotIcons.close,
                      tooltip: l10n.skillsHubClearFilterTooltip,
                      size: 13,
                      padding: const EdgeInsets.all(3),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() {});
                      },
                    ),
                ],
              ),
            ),

            // Skills list
            const SizedBox(height: 12),
            if (filtered.isEmpty)
              Container(
                padding: const EdgeInsets.symmetric(
                  vertical: 28,
                  horizontal: 16,
                ),
                decoration: BoxDecoration(
                  color: colors.bgSubtle,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  children: [
                    Icon(PolyglotIcons.spark, size: 20, color: colors.textMuted),
                    const SizedBox(height: 8),
                    Text(
                      allSkills.isEmpty
                          ? l10n.skillsHubEmptyNone
                          : l10n.skillsHubEmptyNoMatch(_searchCtrl.text.trim()),
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 12.5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l10n.skillsHubEmptySubtitle,
                      textAlign: TextAlign.center,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              )
            else
              Column(
                children: [
                  for (var i = 0; i < filtered.length; i++) ...[
                    if (i > 0) const SizedBox(height: 8),
                    _SkillCard(
                      skill: filtered[i],
                      onPreview: widget.onPreviewSkill != null
                          ? () => widget.onPreviewSkill!(filtered[i])
                          : null,
                      onPromote: !filtered[i].isInCanonicalHub
                          ? () => unawaited(_promoteSkill(filtered[i]))
                          : null,
                      onDelete: filtered[i].source.editable
                          ? () => unawaited(_deleteSkill(filtered[i]))
                          : null,
                    ),
                  ],
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _buildCreateCard(PolyglotColors colors, AppLocalizations l10n) {
    final hasWorkspace =
        widget.workingDirectory != null &&
        widget.workingDirectory!.trim().isNotEmpty;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                l10n.skillsHubCreateHeading,
                style: PolyglotTypography.mono(
                  colors.textMuted,
                  size: 10,
                  weight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              if (hasWorkspace)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _ScopePill(
                      label: l10n.skillsHubScopeGlobal,
                      selected: !_workspaceScoped,
                      onTap: () => setState(() => _workspaceScoped = false),
                    ),
                    const SizedBox(width: 4),
                    _ScopePill(
                      label: l10n.skillsHubScopeWorkspace,
                      selected: _workspaceScoped,
                      onTap: () => setState(() => _workspaceScoped = true),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 10),
          _inlineField(
            colors,
            controller: _slugCtrl,
            hint: l10n.skillsHubSlugHint,
            mono: true,
          ),
          const SizedBox(height: 8),
          _inlineField(
            colors,
            controller: _descCtrl,
            hint: l10n.skillsHubShortDescHint,
          ),
          const SizedBox(height: 8),
          _inlineField(
            colors,
            controller: _bodyCtrl,
            hint: l10n.skillsHubInstructionsHint,
            maxLines: 4,
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: PolyglotChip(
              onTap: () => unawaited(_createSkill()),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              borderRadius: 7,
              backgroundColor: colors.accentPrimary,
              child: Text(
                l10n.skillsHubCreateButton,
                style: PolyglotTypography.uiLabel(
                  Colors.white,
                  size: 11.5,
                  weight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _inlineField(
    PolyglotColors colors, {
    required TextEditingController controller,
    required String hint,
    bool mono = false,
    int maxLines = 1,
  }) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
    decoration: BoxDecoration(
      color: colors.bgCanvas,
      borderRadius: BorderRadius.circular(7),
      border: Border.all(color: colors.borderSubtle),
    ),
    child: TextField(
      controller: controller,
      maxLines: maxLines,
      style: mono
          ? PolyglotTypography.mono(colors.textPrimary, size: 12)
          : PolyglotTypography.uiLabel(
              colors.textPrimary,
              size: 12,
              weight: FontWeight.w400,
            ),
      decoration: InputDecoration(
        isDense: true,
        border: InputBorder.none,
        contentPadding: EdgeInsets.zero,
        hintText: hint,
        hintStyle: mono
            ? PolyglotTypography.mono(colors.textMuted, size: 12)
            : PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 12,
                weight: FontWeight.w400,
              ),
      ),
    ),
  );
}

final class _SkillCard extends StatelessWidget {
  const _SkillCard({
    required this.skill,
    this.onPreview,
    this.onPromote,
    this.onDelete,
  });

  final PolyglotSkill skill;
  final VoidCallback? onPreview;
  final VoidCallback? onPromote;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.fromLTRB(13, 11, 11, 11),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        '/${skill.slug}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.mono(
                          colors.textPrimary,
                          size: 12,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 7),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: skill.isInCanonicalHub
                            ? colors.bgAccentSubtle
                            : colors.bgElevated,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        skill.source.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.mono(
                          skill.isInCanonicalHub
                              ? colors.accentPrimary
                              : colors.textSecondary,
                          size: 9.5,
                          weight: FontWeight.w500,
                        ),
                      ),
                    ),
                    if (skill.alsoFoundIn.isNotEmpty) ...[
                      const SizedBox(width: 5),
                      Text(
                        '+${skill.alsoFoundIn.length}',
                        style: PolyglotTypography.mono(
                          colors.textMuted,
                          size: 9.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (onPreview != null)
                PolyglotChip(
                  onTap: onPreview,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  borderRadius: 5,
                  backgroundColor: colors.bgElevated,
                  child: Text(
                    l10n.skillsHubInspect,
                    style: PolyglotTypography.uiLabel(
                      colors.textSecondary,
                      size: 10.5,
                    ),
                  ),
                ),
              if (onPromote != null) ...[
                const SizedBox(width: 5),
                PolyglotChip(
                  onTap: onPromote,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  borderRadius: 5,
                  backgroundColor: colors.bgAccentSubtle,
                  child: Text(
                    l10n.skillsHubPromote,
                    style: PolyglotTypography.uiLabel(
                      colors.accentPrimary,
                      size: 10.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              if (onDelete != null) ...[
                const SizedBox(width: 4),
                PolyglotIconButton(
                  icon: PolyglotIcons.clear,
                  tooltip: l10n.skillsHubRemoveTooltip(skill.source.label),
                  size: 13,
                  padding: const EdgeInsets.all(4),
                  onPressed: onDelete,
                ),
              ],
            ],
          ),
          const SizedBox(height: 5),
          Text(
            skill.description,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.uiLabel(
              colors.textSecondary,
              size: 11.5,
              weight: FontWeight.w400,
            ),
          ),
          if (skill.requiredMcpHints.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              l10n.skillsHubUsesMcp(skill.requiredMcpHints.join(' · ')),
              style: PolyglotTypography.mono(
                colors.accentSecondary,
                size: 10,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

final class _SourceTogglePill extends StatefulWidget {
  const _SourceTogglePill({
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<_SourceTogglePill> createState() => _SourceTogglePillState();
}

final class _SourceTogglePillState extends State<_SourceTogglePill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            color: _hovered
                ? colors.bgHover
                : (widget.enabled
                      ? colors.bgElevated
                      : colors.bgCanvas.withValues(alpha: 0.5)),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: widget.enabled
                  ? colors.accentPrimary.withValues(alpha: 0.45)
                  : (_hovered
                        ? colors.borderStrong
                        : colors.borderSubtle.withValues(alpha: 0.65)),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              StatusDot(
                color: widget.enabled ? colors.statusOk : colors.textMuted,
                size: 6,
              ),
              const SizedBox(width: 6),
              Text(
                widget.label,
                style: PolyglotTypography.uiLabel(
                  widget.enabled || _hovered
                      ? colors.textPrimary
                      : colors.textMuted,
                  size: 11.5,
                  weight: widget.enabled ? FontWeight.w500 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _ScopePill extends StatefulWidget {
  const _ScopePill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_ScopePill> createState() => _ScopePillState();
}

final class _ScopePillState extends State<_ScopePill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: widget.selected
                ? colors.bgAccentSubtle
                : (_hovered ? colors.bgHover : colors.bgCanvas),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: widget.selected
                  ? colors.accentPrimary.withValues(alpha: 0.45)
                  : colors.borderSubtle.withValues(alpha: 0.65),
            ),
          ),
          child: Text(
            widget.label,
            style: PolyglotTypography.uiLabel(
              widget.selected
                  ? colors.accentPrimary
                  : (_hovered ? colors.textPrimary : colors.textMuted),
              size: 11,
              weight: widget.selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
