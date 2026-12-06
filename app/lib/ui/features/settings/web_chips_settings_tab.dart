import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../services/app_settings.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/web_chip_brand_icons.dart';
import '../../design/web_chip_presets.dart';
import 'settings_primitives.dart';

/// Settings tab managing Polyglot's pluggable [WebChipPresetRegistry]:
/// - Structured inline Website Chips & inline progressive-disclosure cards
/// - Icon source preference (`Auto | Brand | Monochrome`)
/// - Interactive live URL preview sandbox
/// - User-authored Custom URL Rule plugins
/// - Category-filtered toggles for all 26 built-in site plugins
final class WebChipsSettingsTab extends StatefulWidget {
  const WebChipsSettingsTab({
    super.key,
    required this.settingsService,
    this.registry,
  });

  final SettingsService settingsService;
  final WebChipPresetRegistry? registry;

  @override
  State<WebChipsSettingsTab> createState() => _WebChipsSettingsTabState();
}

enum _CustomRuleFormMode { customPattern, builtInPreset }

final class _WebChipsSettingsTabState extends State<WebChipsSettingsTab> {
  WebChipCategory? _selectedCategory;
  final TextEditingController _testerController = TextEditingController(
    text: 'https://github.com/eicc27/polyglot/pull/3',
  );
  bool _showRuleForm = false;
  _CustomRuleFormMode _ruleFormMode = _CustomRuleFormMode.customPattern;
  String _selectedPresetId = 'gitlab';
  String? _editingHostPluginId;
  final TextEditingController _ruleNameController = TextEditingController();
  final TextEditingController _ruleHostController = TextEditingController();
  final TextEditingController _rulePathController = TextEditingController();
  final TextEditingController _ruleBadgeController = TextEditingController();
  final TextEditingController _ruleTemplateController = TextEditingController();
  final TextEditingController _inlineHostController = TextEditingController();

  static const List<(String label, String url)> _sampleUrls = [
    ('GitHub PR', 'https://github.com/eicc27/polyglot/pull/3'),
    (
      'Figma',
      'https://www.figma.com/design/5rMMUrca0j/Polyglot-M4?node-id=85-150',
    ),
    ('arXiv', 'https://arxiv.org/abs/2401.12345'),
    ('YouTube', 'https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=125s'),
    ('Linear', 'https://linear.app/polyglot/issue/ENG-412/prompt-queue'),
    ('pub.dev', 'https://pub.dev/packages/gpt_markdown'),
  ];

  static String _hostHintForPreset(String presetId) => switch (presetId) {
    'gitlab' => 'git.company.com or *.corp.dev',
    'github' => 'github.company.com or *.corp.dev',
    'bitbucket' => 'stash.company.com or *.corp.dev',
    'codeberg' => 'git.myserver.org or *.corp.dev',
    'jira' => 'issues.company.com or *.corp.dev',
    _ => 'host.company.com or *.corp.dev',
  };

  @override
  void dispose() {
    _testerController.dispose();
    _ruleNameController.dispose();
    _ruleHostController.dispose();
    _rulePathController.dispose();
    _ruleBadgeController.dispose();
    _ruleTemplateController.dispose();
    _inlineHostController.dispose();
    super.dispose();
  }

  Future<void> _saveCustomRule(List<WebChipPresetPlugin> builtIns) async {
    final host = _ruleHostController.text.trim();
    if (host.isEmpty) return;

    if (_ruleFormMode == _CustomRuleFormMode.builtInPreset) {
      final preset = builtIns
          .where((p) => p.id == _selectedPresetId)
          .firstOrNull;
      final normalizedHost = WebChipCustomRuleConfig.normalizeHostPattern(host);
      if (normalizedHost.isEmpty) return;
      final explicitName = _ruleNameController.text.trim();
      await widget.settingsService.addSelfHostedWebChipDomain(
        presetId: _selectedPresetId,
        hostPattern: normalizedHost,
        presetDisplayName: preset?.displayName ?? _selectedPresetId,
        siteLabel: explicitName.isNotEmpty ? explicitName : null,
      );
      if (!mounted) return;
      _ruleNameController.clear();
      _ruleHostController.clear();
      setState(() => _showRuleForm = false);
      return;
    }

    final name = _ruleNameController.text.trim().isNotEmpty
        ? _ruleNameController.text.trim()
        : host;
    final path = _rulePathController.text.trim();
    final badge = _ruleBadgeController.text.trim();
    final tpl = _ruleTemplateController.text.trim();

    final rule = WebChipCustomRuleConfig(
      id: 'rule-${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      hostPattern: host,
      pathPattern: path.isNotEmpty ? path : null,
      siteLabel: name,
      kindBadge: badge.isNotEmpty ? badge : null,
      labelTemplate: tpl.isNotEmpty ? tpl : null,
      enabled: true,
    );
    await widget.settingsService.upsertCustomWebChipRule(rule);
    if (!mounted) return;
    _ruleNameController.clear();
    _ruleHostController.clear();
    _rulePathController.clear();
    _ruleBadgeController.clear();
    _ruleTemplateController.clear();
    setState(() => _showRuleForm = false);
  }

  Future<void> _saveInlinePluginHost(WebChipPresetPlugin plugin) async {
    final raw = _inlineHostController.text.trim();
    final normalized = WebChipCustomRuleConfig.normalizeHostPattern(raw);
    if (normalized.isEmpty) return;
    await widget.settingsService.addSelfHostedWebChipDomain(
      presetId: plugin.id,
      hostPattern: normalized,
      presetDisplayName: plugin.displayName,
    );
    if (!mounted) return;
    _inlineHostController.clear();
    setState(() => _editingHostPluginId = null);
  }

  void _toggleInlineHostEditor(String pluginId) {
    setState(() {
      if (_editingHostPluginId == pluginId) {
        _editingHostPluginId = null;
        _inlineHostController.clear();
      } else {
        _editingHostPluginId = pluginId;
        _inlineHostController.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final registry = widget.registry ?? WebChipRegistryScope.of(context);
    final settings = widget.settingsService.settings;
    final builtIns = registry.builtInAndExtensionPlugins;
    final selfHostablePlugins = builtIns
        .where((p) => p.supportsSelfHostedAliases)
        .toList(growable: false);
    final selectedPreset =
        selfHostablePlugins
            .where((p) => p.id == _selectedPresetId)
            .firstOrNull ??
        selfHostablePlugins.firstOrNull;
    final filtered = _selectedCategory == null
        ? builtIns
        : builtIns
              .where((p) => p.category == _selectedCategory)
              .toList(growable: false);

    final testUrl = _testerController.text.trim();
    final testUri = Uri.tryParse(testUrl);
    final testMatch = testUri != null ? registry.resolve(testUri) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // 1. General Behavior & Progressive Disclosure
        SettingsSectionCard(
          eyebrow: 'CHIP BEHAVIOR',
          title: 'Structured Website Chips',
          description:
              'Turn supported links into compact inline chips with zero network latency. Click a chip to expand its full card inline; Ctrl/⌘+Click opens the URL directly.',
          trailing: SettingsToggleSwitch(
            value: settings.webChipPresetsEnabled,
            onChanged: (v) =>
                unawaited(widget.settingsService.setWebChipPresetsEnabled(v)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Chip icon source',
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Use bundled brand SVGs, live favicons, or zero-network monochrome glyphs.',
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11.5,
                            weight: FontWeight.w400,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  SettingsSegmentedControl<WebChipIconPreference>(
                    value: settings.webChipIconPreference,
                    items: [
                      for (final item in WebChipIconPreference.values)
                        (item, item.label),
                    ],
                    onChanged: (pref) => unawaited(
                      widget.settingsService.setWebChipIconPreference(pref),
                    ),
                  ),
                ],
              ),
              const SettingsCardDivider(),
              SettingsToggleRow(
                title: 'Inline expandable preview cards',
                subtitle:
                    'Clicking any Website Chip smoothly reveals its site-native card directly inside the message without leaving the conversation.',
                value: settings.interactiveWebChipsEnabled,
                onChanged: (v) => unawaited(
                  widget.settingsService.setInteractiveWebChipsEnabled(v),
                ),
              ),
              const SettingsCardDivider(),
              SettingsToggleRow(
                title: 'Live authenticated metadata enrichment',
                subtitle:
                    'Uses Polyglot Built-in Browser cookies (and optional local gh CLI) to load live PR status, diff metrics, and rich page summaries.',
                value: settings.webChipLiveFetchEnabled,
                onChanged: (v) => unawaited(
                  widget.settingsService.setWebChipLiveFetchEnabled(v),
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 16),

        // 2. Live URL Preview Sandbox
        SettingsSectionCard(
          eyebrow: 'LIVE SANDBOX',
          title: 'Preview Chip Resolution',
          description:
              'Paste any URL or pick a sample below to see which plugin matches and how the chip renders.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsTextField(
                controller: _testerController,
                mono: true,
                leadingIcon: Icons.link_rounded,
                showClear: true,
                hintText: 'https://github.com/owner/repo/pull/42',
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final sample in _sampleUrls)
                    SettingsFilterChip(
                      label: sample.$1,
                      selected: testUrl == sample.$2,
                      onTap: () {
                        _testerController.text = sample.$2;
                        setState(() {});
                      },
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: colors.bgCanvas,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: colors.borderSubtle.withValues(alpha: 0.7),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: _PreviewChipBadge(
                        url: testUrl,
                        descriptor: testMatch,
                        iconPreference: settings.webChipIconPreference,
                      ),
                    ),
                    const SizedBox(width: 10),
                    SettingsStatusBadge(
                      label: testMatch != null
                          ? 'PLUGIN: ${testMatch.pluginId.toUpperCase()}'
                          : 'FALLBACK: FAVICON',
                      tone: testMatch != null
                          ? SettingsTone.accent
                          : SettingsTone.neutral,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 16),

        // 3. Custom URL Rules & Self-Hosted Domains
        SettingsSectionCard(
          eyebrow: 'CUSTOM PLUGINS (${settings.customWebChipRules.length})',
          title: 'Custom URL Rules',
          description:
              'Bind self-hosted GitLab, GitHub, or Jira domains to built-in styles, or add custom regex rules for internal links.',
          trailing: SettingsButton(
            label: _showRuleForm ? 'Cancel' : 'Add Rule',
            icon: _showRuleForm ? PolyglotIcons.close : Icons.add_rounded,
            variant: _showRuleForm
                ? SettingsButtonVariant.quiet
                : SettingsButtonVariant.secondary,
            compact: true,
            onTap: () => setState(() => _showRuleForm = !_showRuleForm),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_showRuleForm) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.bgCanvas,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: colors.borderSubtle.withValues(alpha: 0.75),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (selfHostablePlugins.isNotEmpty) ...[
                        SettingsSegmentedControl<_CustomRuleFormMode>(
                          value: _ruleFormMode,
                          expand: true,
                          items: const [
                            (
                              _CustomRuleFormMode.customPattern,
                              'Custom Pattern',
                            ),
                            (
                              _CustomRuleFormMode.builtInPreset,
                              'Self-Hosted Preset',
                            ),
                          ],
                          onChanged: (mode) =>
                              setState(() => _ruleFormMode = mode),
                        ),
                        const SizedBox(height: 10),
                      ],
                      if (_ruleFormMode ==
                              _CustomRuleFormMode.builtInPreset &&
                          selectedPreset != null) ...[
                        Text(
                          'Built-in style',
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 11,
                            weight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final plugin in selfHostablePlugins)
                              SettingsFilterChip(
                                label: plugin.displayName,
                                selected: plugin.id == selectedPreset.id,
                                leading: WebChipIcon(
                                  urlOrHost: plugin.sampleDomains.isNotEmpty
                                      ? 'https://${plugin.sampleDomains.first}'
                                      : '',
                                  brandIconId: plugin.brandIconId,
                                  size: 12,
                                  iconPreference:
                                      WebChipIconPreference.bundledSvgFirst,
                                ),
                                onTap: () => setState(
                                  () => _selectedPresetId = plugin.id,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: SettingsTextField(
                                controller: _ruleHostController,
                                label: 'Host or URL *',
                                hintText: _hostHintForPreset(selectedPreset.id),
                                mono: true,
                                onSubmitted: (_) =>
                                    unawaited(_saveCustomRule(builtIns)),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SettingsTextField(
                                controller: _ruleNameController,
                                label: 'Display name (optional)',
                                hintText: selectedPreset.displayName,
                                onSubmitted: (_) =>
                                    unawaited(_saveCustomRule(builtIns)),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Text(
                                'Applies full ${selectedPreset.displayName} chips, card theme, quick actions & live API metadata.',
                                style: PolyglotTypography.uiLabel(
                                  colors.textMuted,
                                  size: 11,
                                  weight: FontWeight.w400,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            SettingsButton(
                              label: 'Save Custom Rule',
                              icon: PolyglotIcons.check,
                              variant: SettingsButtonVariant.primary,
                              compact: true,
                              onTap: () =>
                                  unawaited(_saveCustomRule(builtIns)),
                            ),
                          ],
                        ),
                      ] else ...[
                        Row(
                          children: [
                            Expanded(
                              child: SettingsTextField(
                                controller: _ruleNameController,
                                label: 'Display name',
                                hintText: 'Internal Docs',
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SettingsTextField(
                                controller: _ruleHostController,
                                label: 'Host pattern *',
                                hintText: '*.corp.dev',
                                mono: true,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: SettingsTextField(
                                controller: _rulePathController,
                                label: 'Path regex (optional)',
                                hintText: r'^/rfc/(\d+)',
                                mono: true,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SettingsTextField(
                                controller: _ruleBadgeController,
                                label: 'Kind badge (optional)',
                                hintText: 'RFC / Wiki / Spec',
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SettingsTextField(
                          controller: _ruleTemplateController,
                          label:
                              'Label template (tokens: {site}, {host}, {slug}, {seg1}, {g1})',
                          hintText: '{site} #{g1} · {slug}',
                          mono: true,
                        ),
                        const SizedBox(height: 10),
                        Align(
                          alignment: Alignment.centerRight,
                          child: SettingsButton(
                            label: 'Save Custom Rule',
                            icon: PolyglotIcons.check,
                            variant: SettingsButtonVariant.primary,
                            compact: true,
                            onTap: () => unawaited(_saveCustomRule(builtIns)),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (settings.customWebChipRules.isNotEmpty)
                  const SizedBox(height: 10),
              ],
              if (settings.customWebChipRules.isEmpty && !_showRuleForm)
                Text(
                  'No custom rules yet. Click Add Rule to map a self-hosted domain or custom URL pattern.',
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                    weight: FontWeight.w400,
                  ),
                )
              else
                for (var i = 0; i < settings.customWebChipRules.length; i++)
                  _buildCustomRuleRow(
                    colors,
                    settings.customWebChipRules[i],
                    settings.webChipIconPreference,
                    registry,
                    isLast: i == settings.customWebChipRules.length - 1,
                  ),
            ],
          ),
        ),

        const SizedBox(height: 16),

        // 4. Built-in Preset Plugins by Category
        SettingsSectionCard(
          eyebrow: 'BUILT-IN PRESETS (${builtIns.length})',
          title: 'Supported Website Plugins',
          description:
              'Filter by category and enable or disable individual site matchers.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  SettingsFilterChip(
                    label: 'All (${builtIns.length})',
                    selected: _selectedCategory == null,
                    onTap: () => setState(() => _selectedCategory = null),
                  ),
                  for (final cat in WebChipCategory.values.where(
                    (c) => c != WebChipCategory.custom,
                  ))
                    SettingsFilterChip(
                      label: cat.label,
                      selected: _selectedCategory == cat,
                      onTap: () => setState(() => _selectedCategory = cat),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Opacity(
                opacity: settings.webChipPresetsEnabled ? 1.0 : 0.5,
                child: Column(
                  children: [
                    for (var i = 0; i < filtered.length; i++)
                      _buildPresetPluginRow(
                        colors,
                        filtered[i],
                        settings,
                        isLast: i == filtered.length - 1,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCustomRuleRow(
    PolyglotColors colors,
    WebChipCustomRuleConfig rule,
    WebChipIconPreference iconPreference,
    WebChipPresetRegistry registry, {
    required bool isLast,
  }) {
    final presetPlugin = rule.isPresetAlias
        ? registry.byId(rule.presetId!)
        : null;
    final badgeLabel = rule.isPresetAlias
        ? '${(presetPlugin?.displayName ?? rule.presetId!).toUpperCase()} STYLE'
        : rule.kindBadge?.toUpperCase();
    final brandIconId = rule.isPresetAlias
        ? (presetPlugin?.brandIconId ?? rule.presetId)
        : 'custom';

    return Container(
      margin: EdgeInsets.only(bottom: isLast ? 0 : 6),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.7)),
      ),
      child: Row(
        children: [
          WebChipIcon(
            urlOrHost: 'https://${rule.hostPattern}',
            brandIconId: brandIconId,
            size: 14,
            iconPreference: iconPreference,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        rule.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 12,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (badgeLabel != null) ...[
                      const SizedBox(width: 6),
                      SettingsStatusBadge(
                        label: badgeLabel,
                        tone: SettingsTone.accent,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  !rule.isPresetAlias && rule.pathPattern != null
                      ? '${rule.hostPattern}  ·  ${rule.pathPattern}'
                      : rule.hostPattern,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.mono(colors.textMuted, size: 10.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SettingsToggleSwitch(
            value: rule.enabled,
            onChanged: (v) => unawaited(
              widget.settingsService.upsertCustomWebChipRule(
                rule.copyWith(enabled: v),
              ),
            ),
          ),
          const SizedBox(width: 4),
          SettingsIconButton(
            icon: PolyglotIcons.close,
            tooltip: 'Delete custom rule',
            danger: true,
            compact: true,
            onTap: () => unawaited(
              widget.settingsService.removeCustomWebChipRule(rule.id),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPresetPluginRow(
    PolyglotColors colors,
    WebChipPresetPlugin plugin,
    AppSettings settings, {
    required bool isLast,
  }) {
    final enabled = !settings.disabledWebChipPlugins.contains(plugin.id);
    final aliases = plugin.supportsSelfHostedAliases
        ? settings.customWebChipRules
              .where((r) => r.presetId == plugin.id)
              .toList(growable: false)
        : const <WebChipCustomRuleConfig>[];
    final isEditingHost =
        plugin.supportsSelfHostedAliases && _editingHostPluginId == plugin.id;

    return Container(
      margin: EdgeInsets.only(bottom: isLast ? 0 : 6),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.65)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              WebChipIcon(
                urlOrHost: plugin.sampleDomains.isNotEmpty
                    ? 'https://${plugin.sampleDomains.first}'
                    : '',
                brandIconId: plugin.brandIconId,
                size: 15,
                iconPreference: settings.webChipIconPreference,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          plugin.displayName,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                        SettingsStatusBadge(
                          label: plugin.category.label.toUpperCase(),
                        ),
                        if (aliases.isNotEmpty)
                          SettingsStatusBadge(
                            label:
                                '${aliases.length} ${aliases.length == 1 ? 'HOST' : 'HOSTS'}',
                            tone: SettingsTone.accent,
                          ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      plugin.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              if (plugin.supportsSelfHostedAliases) ...[
                const SizedBox(width: 6),
                SettingsIconButton(
                  icon: isEditingHost
                      ? PolyglotIcons.close
                      : Icons.add_link_rounded,
                  tooltip: isEditingHost
                      ? 'Close self-hosted domain input'
                      : 'Add self-hosted ${plugin.displayName} domain',
                  compact: true,
                  onTap: settings.webChipPresetsEnabled
                      ? () => _toggleInlineHostEditor(plugin.id)
                      : null,
                ),
              ],
              const SizedBox(width: 6),
              SettingsToggleSwitch(
                value: enabled,
                onChanged: settings.webChipPresetsEnabled
                    ? (v) => unawaited(
                        widget.settingsService.setWebChipPluginEnabled(
                          plugin.id,
                          v,
                        ),
                      )
                    : null,
              ),
            ],
          ),
          if (aliases.isNotEmpty) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(left: 25),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final alias in aliases)
                    Opacity(
                      opacity: alias.enabled ? 1.0 : 0.52,
                      child: SettingsFilterChip(
                        label: alias.hostPattern,
                        mono: true,
                        onRemove: () => unawaited(
                          widget.settingsService.removeCustomWebChipRule(
                            alias.id,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (isEditingHost) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(left: 25),
              child: Row(
                children: [
                  Expanded(
                    child: SettingsTextField(
                      controller: _inlineHostController,
                      mono: true,
                      hintText: _hostHintForPreset(plugin.id),
                      onSubmitted: (_) =>
                          unawaited(_saveInlinePluginHost(plugin)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SettingsButton(
                    label: 'Add',
                    icon: PolyglotIcons.check,
                    variant: SettingsButtonVariant.primary,
                    onTap: () => unawaited(_saveInlinePluginHost(plugin)),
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

final class _PreviewChipBadge extends StatelessWidget {
  const _PreviewChipBadge({
    required this.url,
    required this.descriptor,
    required this.iconPreference,
  });

  final String url;
  final WebChipDescriptor? descriptor;
  final WebChipIconPreference iconPreference;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final d = descriptor;
    final label = d?.label ?? (Uri.tryParse(url)?.host ?? 'Invalid URL');

    return Container(
      constraints: const BoxConstraints(maxWidth: 310),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.9)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          WebChipIcon(
            urlOrHost: url,
            brandIconId: d?.brandIconId,
            size: 13,
            iconPreference: iconPreference,
          ),
          const SizedBox(width: 5.5),
          if (d?.kindBadge != null) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1),
              decoration: BoxDecoration(
                color: colors.bgAccentSubtle,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                d!.kindBadge!,
                style: PolyglotTypography.monoBadge(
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
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.mono(
                colors.textPrimary,
                size: 11,
                weight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 4.5),
          Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 13,
            color: colors.textMuted,
          ),
        ],
      ),
    );
  }
}
