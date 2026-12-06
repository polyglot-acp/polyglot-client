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

final class _WebChipsSettingsTabState extends State<WebChipsSettingsTab> {
  WebChipCategory? _selectedCategory;
  final TextEditingController _testerController = TextEditingController(
    text: 'https://github.com/eicc27/polyglot/pull/3',
  );
  bool _showRuleForm = false;
  final TextEditingController _ruleNameController = TextEditingController();
  final TextEditingController _ruleHostController = TextEditingController();
  final TextEditingController _rulePathController = TextEditingController();
  final TextEditingController _ruleBadgeController = TextEditingController();
  final TextEditingController _ruleTemplateController = TextEditingController();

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

  @override
  void dispose() {
    _testerController.dispose();
    _ruleNameController.dispose();
    _ruleHostController.dispose();
    _rulePathController.dispose();
    _ruleBadgeController.dispose();
    _ruleTemplateController.dispose();
    super.dispose();
  }

  Future<void> _saveCustomRule() async {
    final host = _ruleHostController.text.trim();
    if (host.isEmpty) return;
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

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final registry = widget.registry ?? WebChipRegistryScope.of(context);
    final settings = widget.settingsService.settings;
    final builtIns = registry.builtInAndExtensionPlugins;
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

        // 3. Custom URL Rules
        SettingsSectionCard(
          eyebrow: 'CUSTOM PLUGINS (${settings.customWebChipRules.length})',
          title: 'Custom URL Rules',
          description:
              'Add internal wikis, issue trackers, or self-hosted Git domains. Custom rules take priority over built-in presets.',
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
                          onTap: () => unawaited(_saveCustomRule()),
                        ),
                      ),
                    ],
                  ),
                ),
                if (settings.customWebChipRules.isNotEmpty)
                  const SizedBox(height: 10),
              ],
              if (settings.customWebChipRules.isEmpty && !_showRuleForm)
                Text(
                  'No custom rules yet. Click Add Rule to match private or self-hosted URLs.',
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
    WebChipIconPreference iconPreference, {
    required bool isLast,
  }) {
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
            brandIconId: 'custom',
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
                    Text(
                      rule.name,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12,
                        weight: FontWeight.w600,
                      ),
                    ),
                    if (rule.kindBadge != null) ...[
                      const SizedBox(width: 6),
                      SettingsStatusBadge(
                        label: rule.kindBadge!.toUpperCase(),
                        tone: SettingsTone.accent,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  rule.pathPattern != null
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
    return Container(
      margin: EdgeInsets.only(bottom: isLast ? 0 : 6),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.65)),
      ),
      child: Row(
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
                Row(
                  children: [
                    Text(
                      plugin.displayName,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(width: 7),
                    SettingsStatusBadge(label: plugin.category.label.toUpperCase()),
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
          const SizedBox(width: 10),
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
