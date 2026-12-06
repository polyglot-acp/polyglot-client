import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../services/app_settings.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/web_chip_brand_icons.dart';
import '../../design/web_chip_presets.dart';

/// Settings tab showcasing Polyglot's pluggable [WebChipPresetRegistry]:
/// - Master enable/disable switch and icon mode (`Bundled SVGs | Live Favicons | Monochrome`)
/// - Interactive live URL tester rendering resolved semantic chips on the fly
/// - User-authored Custom URL Rule plugins persisted in `settings.json`
/// - Category-filtered per-plugin toggles for all built-in website presets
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
    ('Figma', 'https://www.figma.com/design/5rMMUrca0j/Polyglot-M4?node-id=85-150'),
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
        // 1. Header & Global Plugin Hub Preferences
        Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Website Chip Plugin Hub',
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 13,
                            weight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Pure local URI matcher plugins layered over cached favicons for zero-latency semantic labels',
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
                  _CompactToggle(
                    value: settings.webChipPresetsEnabled,
                    onChanged: (v) => unawaited(
                      widget.settingsService.setWebChipPresetsEnabled(v),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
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
                          'Choose frame-0 bundled brand SVGs, live favicons, or zero-network monochrome icons',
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
                  _IconPreferencePicker(
                    value: settings.webChipIconPreference,
                    onChanged: (pref) => unawaited(
                      widget.settingsService.setWebChipIconPreference(pref),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Interactive chip popover cards',
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Click any website chip to preview live basic info & quick actions (Ctrl/⌘+Click opens directly)',
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11,
                            weight: FontWeight.w400,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  _CompactToggle(
                    value: settings.interactiveWebChipsEnabled,
                    onChanged: (v) => unawaited(
                      widget.settingsService.setInteractiveWebChipsEnabled(v),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Live authenticated metadata fetch',
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Reuse Polyglot Built-in Browser cookies/sessions (and optional local gh CLI) for live PR/issue/page cards',
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11,
                            weight: FontWeight.w400,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  _CompactToggle(
                    value: settings.webChipLiveFetchEnabled,
                    onChanged: (v) => unawaited(
                      widget.settingsService.setWebChipLiveFetchEnabled(v),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // 2. Interactive Live URL Preview Sandbox
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'LIVE CHIP PREVIEW',
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 10,
                  weight: FontWeight.w600,
                ).copyWith(letterSpacing: 0.7),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _testerController,
                onChanged: (_) => setState(() {}),
                style: PolyglotTypography.mono(colors.textPrimary, size: 11.5),
                decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: colors.bgCanvas,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  hintText: 'Paste any https:// URL to preview chip resolution…',
                  hintStyle: PolyglotTypography.mono(
                    colors.textMuted,
                    size: 11.5,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(7),
                    borderSide: BorderSide(
                      color: colors.borderSubtle.withValues(alpha: 0.7),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(7),
                    borderSide: BorderSide(
                      color: colors.borderSubtle.withValues(alpha: 0.7),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(7),
                    borderSide: BorderSide(color: colors.accentPrimary),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 5,
                runSpacing: 5,
                children: [
                  for (final sample in _sampleUrls)
                    _MiniSamplePill(
                      label: sample.$1,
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
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: colors.bgCanvas,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    _PreviewChipBadge(
                      url: testUrl,
                      descriptor: testMatch,
                      iconPreference: settings.webChipIconPreference,
                    ),
                    const Spacer(),
                    Text(
                      testMatch != null
                          ? 'plugin: ${testMatch.pluginId}'
                          : 'fallback: WebsiteFavicon',
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 10,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),

        // 3. Custom User Rules (Extensible Plugin Rules)
        Row(
          children: [
            Text(
              'CUSTOM URL RULE PLUGINS (${settings.customWebChipRules.length})',
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 10.5,
                weight: FontWeight.w600,
              ).copyWith(letterSpacing: 0.7),
            ),
            const Spacer(),
            _QuietPillAction(
              label: _showRuleForm ? 'Cancel' : '+ Add rule',
              onTap: () => setState(() => _showRuleForm = !_showRuleForm),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_showRuleForm) ...[
          Container(
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: colors.bgElevated,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _RuleField(
                        controller: _ruleNameController,
                        label: 'Display name',
                        hint: 'Internal Docs',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _RuleField(
                        controller: _ruleHostController,
                        label: 'Host pattern *',
                        hint: '*.corp.dev or docs.example.com',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _RuleField(
                        controller: _rulePathController,
                        label: 'Path regex (optional)',
                        hint: r'^/rfc/(\d+)',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _RuleField(
                        controller: _ruleBadgeController,
                        label: 'Kind badge (optional)',
                        hint: 'RFC / Wiki / Spec',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _RuleField(
                  controller: _ruleTemplateController,
                  label: 'Label template (supports {site}, {host}, {slug}, {seg1}, {g1})',
                  hint: '{site} #{g1} · {slug}',
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerRight,
                  child: _QuietPillAction(
                    label: 'Save custom rule',
                    accent: true,
                    onTap: () => unawaited(_saveCustomRule()),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (settings.customWebChipRules.isEmpty && !_showRuleForm)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: colors.bgSubtle,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Text(
              'No custom rules yet. Add internal wikis, issue trackers, or self-hosted git domains with priority override over built-ins.',
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 11.5,
                weight: FontWeight.w400,
              ),
            ),
          )
        else
          for (final rule in settings.customWebChipRules) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: colors.bgElevated,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Row(
                children: [
                  WebChipIcon(
                    urlOrHost: 'https://${rule.hostPattern}',
                    brandIconId: 'custom',
                    size: 14,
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
                              rule.name,
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 12.5,
                                weight: FontWeight.w500,
                              ),
                            ),
                            if (rule.kindBadge != null) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: colors.bgAccentSubtle,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  rule.kindBadge!,
                                  style: PolyglotTypography.monoBadge(
                                    colors.accentPrimary,
                                    size: 9.5,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        Text(
                          rule.pathPattern != null
                              ? '${rule.hostPattern}  ·  ${rule.pathPattern}'
                              : rule.hostPattern,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.mono(
                            colors.textMuted,
                            size: 10.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _CompactToggle(
                    value: rule.enabled,
                    onChanged: (v) => unawaited(
                      widget.settingsService.upsertCustomWebChipRule(
                        rule.copyWith(enabled: v),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: 'Delete rule',
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => unawaited(
                          widget.settingsService.removeCustomWebChipRule(
                            rule.id,
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            PolyglotIcons.close,
                            size: 13,
                            color: colors.textMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        const SizedBox(height: 18),

        // 4. Built-in Preset Plugins by Category
        Text(
          'BUILT-IN PRESET PLUGINS (${builtIns.length})',
          style: PolyglotTypography.uiLabel(
            colors.textMuted,
            size: 10.5,
            weight: FontWeight.w600,
          ).copyWith(letterSpacing: 0.7),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 5,
          runSpacing: 5,
          children: [
            _CategoryFilterPill(
              label: 'All',
              selected: _selectedCategory == null,
              onTap: () => setState(() => _selectedCategory = null),
            ),
            for (final cat in WebChipCategory.values.where(
              (c) => c != WebChipCategory.custom,
            ))
              _CategoryFilterPill(
                label: cat.label,
                selected: _selectedCategory == cat,
                onTap: () => setState(() => _selectedCategory = cat),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Opacity(
          opacity: settings.webChipPresetsEnabled ? 1.0 : 0.5,
          child: Column(
            children: [
              for (final plugin in filtered)
                Container(
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: colors.bgElevated,
                    borderRadius: BorderRadius.circular(9),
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
                                const SizedBox(width: 6),
                                Text(
                                  plugin.category.label,
                                  style: PolyglotTypography.monoBadge(
                                    colors.textMuted,
                                    size: 9.5,
                                    weight: FontWeight.w400,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 1),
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
                      _CompactToggle(
                        value: !settings.disabledWebChipPlugins.contains(
                          plugin.id,
                        ),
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
                ),
            ],
          ),
        ),
      ],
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
      constraints: const BoxConstraints(maxWidth: 320),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(5),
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
          const SizedBox(width: 5),
          if (d?.kindBadge != null) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              decoration: BoxDecoration(
                color: colors.bgAccentSubtle,
                borderRadius: BorderRadius.circular(3.5),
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
            const SizedBox(width: 4),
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
          const SizedBox(width: 4),
          Icon(
            Icons.north_east_rounded,
            size: 11,
            color: colors.accentPrimary,
          ),
        ],
      ),
    );
  }
}

final class _IconPreferencePicker extends StatelessWidget {
  const _IconPreferencePicker({required this.value, required this.onChanged});

  final WebChipIconPreference value;
  final ValueChanged<WebChipIconPreference> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final item in WebChipIconPreference.values)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => onChanged(item),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: item == value
                        ? colors.bgElevated
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    item.label,
                    style: PolyglotTypography.uiLabel(
                      item == value ? colors.textPrimary : colors.textMuted,
                      size: 11,
                      weight: item == value ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

final class _CategoryFilterPill extends StatelessWidget {
  const _CategoryFilterPill({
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
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: selected ? colors.bgAccentSubtle : colors.bgSubtle,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            label,
            style: PolyglotTypography.uiLabel(
              selected ? colors.accentPrimary : colors.textSecondary,
              size: 11,
              weight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }
}

final class _MiniSamplePill extends StatelessWidget {
  const _MiniSamplePill({required this.label, required this.onTap});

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
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Text(
            label,
            style: PolyglotTypography.monoBadge(
              colors.textSecondary,
              size: 10,
              weight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

final class _RuleField extends StatelessWidget {
  const _RuleField({
    required this.controller,
    required this.label,
    required this.hint,
  });

  final TextEditingController controller;
  final String label;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: PolyglotTypography.uiLabel(
            colors.textSecondary,
            size: 10.5,
            weight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 4),
        TextField(
          controller: controller,
          style: PolyglotTypography.mono(colors.textPrimary, size: 11.5),
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: colors.bgCanvas,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 9,
              vertical: 7,
            ),
            hintText: hint,
            hintStyle: PolyglotTypography.mono(colors.textMuted, size: 11),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(6),
              borderSide: BorderSide(
                color: colors.borderSubtle.withValues(alpha: 0.7),
              ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(6),
              borderSide: BorderSide(
                color: colors.borderSubtle.withValues(alpha: 0.7),
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(6),
              borderSide: BorderSide(color: colors.accentPrimary),
            ),
          ),
        ),
      ],
    );
  }
}

final class _QuietPillAction extends StatelessWidget {
  const _QuietPillAction({
    required this.label,
    required this.onTap,
    this.accent = false,
  });

  final String label;
  final bool accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: accent ? colors.accentPrimary : colors.bgSubtle,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            label,
            style: PolyglotTypography.uiLabel(
              accent ? colors.accentOnPrimary : colors.textPrimary,
              size: 11.5,
              weight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

final class _CompactToggle extends StatelessWidget {
  const _CompactToggle({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: onChanged != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      child: GestureDetector(
        onTap: onChanged != null ? () => onChanged!(!value) : null,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          width: 34,
          height: 19,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            color: value ? colors.accentPrimary : colors.bgHover,
            borderRadius: BorderRadius.circular(10),
          ),
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            width: 15,
            height: 15,
            decoration: BoxDecoration(
              color: value ? colors.accentOnPrimary : colors.textMuted,
              shape: BoxShape.circle,
            ),
          ),
        ),
      ),
    );
  }
}
