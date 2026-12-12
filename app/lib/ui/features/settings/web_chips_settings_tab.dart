import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/web_chip_actions.dart';
import '../../../services/web_chip_yaml_plugin.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/web_chip_brand_icons.dart';
import '../../design/web_chip_presets.dart';
import '../../design/web_chip_site_theme.dart';
import '../../design/website_favicon.dart';
import 'settings_primitives.dart';

/// Settings tab managing Polyglot's pluggable [WebChipPresetRegistry]:
/// - Structured inline Website Chips & inline progressive-disclosure cards
/// - Icon source preference (`Auto | Brand | Monochrome`)
/// - Interactive live URL preview sandbox (chip + card header & buttons)
/// - Hot-swappable YAML style & action plugins with live editor & starter presets
/// - User-authored Custom URL Rule plugins
/// - Category-filtered toggles for all 26 built-in site plugins
final class WebChipsSettingsTab extends StatefulWidget {
  const WebChipsSettingsTab({
    super.key,
    required this.settingsService,
    this.registry,
    this.yamlPluginManager,
  });

  final SettingsService settingsService;
  final WebChipPresetRegistry? registry;
  final WebChipYamlPluginManager? yamlPluginManager;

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

  // Hot-swappable YAML plugin editor & sandbox state
  bool _showCardPreview = false;
  bool _showYamlEditor = false;
  String? _editingYamlOriginalPath;
  final TextEditingController _yamlFileNameController = TextEditingController();
  final TextEditingController _yamlSourceController = TextEditingController();
  final FocusNode _yamlSourceFocusNode = FocusNode();
  bool _copiedEditorYaml = false;
  String? _yamlStatusBanner;
  final Set<String> _expandedSuiteIds = <String>{};

  @override
  void initState() {
    super.initState();
    _yamlSourceFocusNode.addListener(_onYamlEditorFocusChange);
  }

  void _onYamlEditorFocusChange() {
    if (mounted) setState(() {});
  }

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

  static String _iconPreferenceLabel(
    AppLocalizations l10n,
    WebChipIconPreference pref,
  ) => switch (pref) {
    WebChipIconPreference.liveFaviconFirst => l10n.webChipsIconPrefLive,
    WebChipIconPreference.bundledSvgFirst => l10n.webChipsIconPrefBundled,
    WebChipIconPreference.minimalMonochrome => l10n.webChipsIconPrefMono,
  };

  static String _categoryLabel(
    AppLocalizations l10n,
    WebChipCategory category,
  ) => switch (category) {
    WebChipCategory.codeHosting => l10n.webChipsCatCodeHosting,
    WebChipCategory.registriesDocs => l10n.webChipsCatRegistriesDocs,
    WebChipCategory.researchQa => l10n.webChipsCatResearchQa,
    WebChipCategory.socialMedia => l10n.webChipsCatSocialMedia,
    WebChipCategory.designPm => l10n.webChipsCatDesignPm,
    WebChipCategory.newsMedia => l10n.webChipsCatNewsMedia,
    WebChipCategory.custom => l10n.webChipsCatCustom,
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
    _yamlFileNameController.dispose();
    _yamlSourceController.dispose();
    _yamlSourceFocusNode
      ..removeListener(_onYamlEditorFocusChange)
      ..dispose();
    super.dispose();
  }

  void _openNewYamlEditor() {
    setState(() {
      _showYamlEditor = true;
      _editingYamlOriginalPath = null;
      _yamlFileNameController.text = 'custom-site-style.yaml';
      _yamlSourceController.text = WebChipYamlPresets.blankTemplateYaml;
      _yamlStatusBanner = null;
    });
  }

  void _openEditYamlEditor(WebChipYamlPlugin plugin) {
    setState(() {
      _showYamlEditor = true;
      _editingYamlOriginalPath = plugin.filePath;
      _yamlFileNameController.text = plugin.fileName;
      _yamlSourceController.text = plugin.rawYaml;
      _yamlStatusBanner = null;
    });
  }

  void _closeYamlEditor() {
    setState(() {
      _showYamlEditor = false;
      _editingYamlOriginalPath = null;
      _yamlStatusBanner = null;
    });
  }

  Future<void> _saveYamlPlugin() async {
    final manager = widget.yamlPluginManager;
    if (manager == null) return;
    final rawName = _yamlFileNameController.text.trim();
    final source = _yamlSourceController.text;
    if (source.trim().isEmpty) return;

    final fileName = rawName.isNotEmpty
        ? rawName
        : '${WebChipYamlParser.parse(source).id}.yaml';
    final saved = await manager.savePluginYaml(
      fileName: fileName,
      yamlSource: source,
      previousFilePath: _editingYamlOriginalPath,
    );
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _showYamlEditor = false;
      _editingYamlOriginalPath = null;
      _yamlStatusBanner = saved.parseError == null
          ? l10n.webChipsNoticeHotLoaded(saved.name, saved.fileName)
          : l10n.webChipsNoticeSavedWarnings(saved.fileName);
      if (saved.isActive && saved.match.domains.isNotEmpty) {
        _testerController.text = saved.samplePreviewUrl;
      }
    });
  }

  Future<void> _installStarterPreset(WebChipYamlStarterPreset preset) async {
    final manager = widget.yamlPluginManager;
    if (manager == null) return;
    final installed = await manager.installStarterPreset(preset);
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _yamlStatusBanner = l10n.webChipsNoticeStarterLoaded(installed.name);
      _testerController.text = installed.samplePreviewUrl;
    });
  }

  Future<void> _importYamlFiles() async {
    final manager = widget.yamlPluginManager;
    if (manager == null) return;
    final typeGroup = XTypeGroup(
      label: context.l10n.webChipsPickerYamlLabel,
      extensions: const <String>['yaml', 'yml'],
    );
    final files = await openFiles(acceptedTypeGroups: [typeGroup]);
    if (files.isEmpty) return;
    final imported = await manager.importFiles([
      for (final f in files) f.path,
    ]);
    if (!mounted || imported.isEmpty) return;
    final l10n = context.l10n;
    setState(() {
      _yamlStatusBanner = imported.length == 1
          ? l10n.webChipsNoticeImportedOne(imported.first.name)
          : l10n.webChipsNoticeImportedMany(imported.length);
      final firstActive = imported.where((p) => p.isActive).firstOrNull;
      if (firstActive != null) {
        _testerController.text = firstActive.samplePreviewUrl;
      }
    });
  }

  Future<void> _importYamlFolder() async {
    final manager = widget.yamlPluginManager;
    if (manager == null) return;
    final dirPath = await getDirectoryPath(
      confirmButtonText: context.l10n.webChipsPickerSuiteConfirm,
    );
    if (dirPath == null || dirPath.trim().isEmpty) return;
    final imported = await manager.importDirectory(dirPath);
    if (!mounted) return;
    final l10n = context.l10n;
    if (imported.isEmpty) {
      setState(() {
        _yamlStatusBanner = l10n.webChipsNoticeNoYamlInFolder;
      });
      return;
    }
    setState(() {
      final suites = <String>{
        for (final p in imported)
          if (p.suiteId != null) p.suiteId!,
      };
      _yamlStatusBanner = suites.length == 1
          ? l10n.webChipsNoticeImportedSuite(suites.first, imported.length)
          : l10n.webChipsNoticeImportedMultiSuite(
              imported.length,
              suites.length,
            );
      final firstActive = imported.where((p) => p.isActive).firstOrNull;
      if (firstActive != null) {
        _testerController.text = firstActive.samplePreviewUrl;
      }
    });
  }

  Future<void> _openYamlPluginsFolder() async {
    final manager = widget.yamlPluginManager;
    if (manager == null) return;
    final dirPath = manager.pluginsDirPath;
    try {
      await Directory(dirPath).create(recursive: true);
    } catch (_) {
      // Best-effort creation.
    }
    try {
      if (Platform.isWindows) {
        unawaited(Process.start('explorer', <String>[dirPath]));
      } else if (Platform.isMacOS) {
        unawaited(Process.start('open', <String>[dirPath]));
      } else {
        unawaited(Process.start('xdg-open', <String>[dirPath]));
      }
    } catch (_) {
      // Ignore in headless/test environments.
    }
  }

  Future<void> _copyEditorYaml() async {
    await Clipboard.setData(ClipboardData(text: _yamlSourceController.text));
    if (!mounted) return;
    setState(() => _copiedEditorYaml = true);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted && _copiedEditorYaml) {
        setState(() => _copiedEditorYaml = false);
      }
    });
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
    final manager = widget.yamlPluginManager;
    if (manager == null) {
      return _buildContent(context);
    }
    return ListenableBuilder(
      listenable: manager,
      builder: (context, _) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final isDark = context.isDark;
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
    final previewCardTheme = testUri != null
        ? WebChipSiteThemeRegistry.shared.resolve(
            uri: testUri,
            isDark: isDark,
            appColors: colors,
            pluginId: testMatch?.basePresetId ?? testMatch?.pluginId,
          )
        : null;
    final previewActions = testUri != null
        ? WebChipSiteActionsRegistry.shared.resolve(
            testUri,
            title: testMatch?.label,
            presetId: testMatch?.basePresetId ?? testMatch?.pluginId,
          )
        : const <WebChipQuickAction>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // 1. General Behavior & Progressive Disclosure
        SettingsSectionCard(
          eyebrow: l10n.webChipsBehaviorEyebrow,
          title: l10n.webChipsBehaviorTitle,
          description: l10n.webChipsBehaviorDesc,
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
                          l10n.webChipsIconSourceTitle,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          l10n.webChipsIconSourceDesc,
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
                        (item, _iconPreferenceLabel(l10n, item)),
                    ],
                    onChanged: (pref) => unawaited(
                      widget.settingsService.setWebChipIconPreference(pref),
                    ),
                  ),
                ],
              ),
              const SettingsCardDivider(),
              SettingsToggleRow(
                title: l10n.webChipsInlineCardsTitle,
                subtitle: l10n.webChipsInlineCardsSubtitle,
                value: settings.interactiveWebChipsEnabled,
                onChanged: (v) => unawaited(
                  widget.settingsService.setInteractiveWebChipsEnabled(v),
                ),
              ),
              const SettingsCardDivider(),
              SettingsToggleRow(
                title: l10n.webChipsLiveEnrichTitle,
                subtitle: l10n.webChipsLiveEnrichSubtitle,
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
          eyebrow: l10n.webChipsSandboxEyebrow,
          title: l10n.webChipsSandboxTitle,
          description: l10n.webChipsSandboxDesc,
          trailing: SettingsButton(
            label: _showCardPreview
                ? l10n.webChipsHideCard
                : l10n.webChipsPreviewCard,
            variant: SettingsButtonVariant.quiet,
            compact: true,
            onTap: () => setState(() => _showCardPreview = !_showCardPreview),
          ),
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
                          ? l10n.webChipsPluginBadge(
                              testMatch.pluginId.toUpperCase(),
                            )
                          : l10n.webChipsFallbackFaviconBadge,
                      tone: testMatch != null
                          ? SettingsTone.accent
                          : SettingsTone.neutral,
                    ),
                  ],
                ),
              ),
              if ((_showCardPreview || testMatch?.yamlPluginId != null) &&
                  previewCardTheme != null &&
                  testUri != null) ...[
                const SizedBox(height: 8),
                _PreviewCardStrip(
                  url: testUrl,
                  descriptor: testMatch,
                  theme: previewCardTheme,
                  actions: previewActions,
                  iconPreference: settings.webChipIconPreference,
                ),
              ],
            ],
          ),
        ),

        if (widget.yamlPluginManager != null) ...[
          const SizedBox(height: 16),
          _buildYamlPluginsSection(
            context,
            colors,
            widget.yamlPluginManager!,
            settings.webChipIconPreference,
          ),
        ],

        const SizedBox(height: 16),

        // 3. Custom URL Rules & Self-Hosted Domains
        SettingsSectionCard(
          eyebrow: l10n.webChipsCustomPluginsEyebrow(
            settings.customWebChipRules.length,
          ),
          title: l10n.webChipsCustomRulesTitle,
          description: l10n.webChipsCustomRulesDesc,
          trailing: SettingsButton(
            label: _showRuleForm ? l10n.commonCancel : l10n.webChipsAddRule,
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
                          items: [
                            (
                              _CustomRuleFormMode.customPattern,
                              l10n.webChipsCustomPattern,
                            ),
                            (
                              _CustomRuleFormMode.builtInPreset,
                              l10n.webChipsSelfHostedPreset,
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
                          l10n.webChipsBuiltInStyle,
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
                                label: l10n.webChipsHostOrUrlLabel,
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
                                label: l10n.projectFolderDisplayNameOptional,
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
                                l10n.webChipsSelfHostedApplyNote(
                                  selectedPreset.displayName,
                                ),
                                style: PolyglotTypography.uiLabel(
                                  colors.textMuted,
                                  size: 11,
                                  weight: FontWeight.w400,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            SettingsButton(
                              label: l10n.webChipsSaveCustomRule,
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
                                label: l10n.projectFolderDisplayNameLabel,
                                hintText: l10n.webChipsInternalDocsHint,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SettingsTextField(
                                controller: _ruleHostController,
                                label: l10n.webChipsHostPatternLabel,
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
                                label: l10n.webChipsPathRegexLabel,
                                hintText: r'^/rfc/(\d+)',
                                mono: true,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SettingsTextField(
                                controller: _ruleBadgeController,
                                label: l10n.webChipsKindBadgeLabel,
                                hintText: 'RFC / Wiki / Spec',
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SettingsTextField(
                          controller: _ruleTemplateController,
                          label: l10n.webChipsLabelTemplateLabel(
                            '{site}, {host}, {slug}, {seg1}, {g1}',
                          ),
                          hintText: '{site} #{g1} · {slug}',
                          mono: true,
                        ),
                        const SizedBox(height: 10),
                        Align(
                          alignment: Alignment.centerRight,
                          child: SettingsButton(
                            label: l10n.webChipsSaveCustomRule,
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
                  l10n.webChipsNoCustomRules,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                    weight: FontWeight.w400,
                  ),
                )
              else
                for (var i = 0; i < settings.customWebChipRules.length; i++)
                  _buildCustomRuleRow(
                    l10n,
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
          eyebrow: l10n.webChipsBuiltInEyebrow(builtIns.length),
          title: l10n.webChipsBuiltInTitle,
          description: l10n.webChipsBuiltInDesc,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  SettingsFilterChip(
                    label: l10n.webChipsAllCount(builtIns.length),
                    selected: _selectedCategory == null,
                    onTap: () => setState(() => _selectedCategory = null),
                  ),
                  for (final cat in WebChipCategory.values.where(
                    (c) => c != WebChipCategory.custom,
                  ))
                    SettingsFilterChip(
                      label: _categoryLabel(l10n, cat),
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
                        l10n,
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

  Widget _buildYamlPluginsSection(
    BuildContext context,
    PolyglotColors colors,
    WebChipYamlPluginManager manager,
    WebChipIconPreference iconPreference,
  ) {
    final l10n = context.l10n;
    final plugins = manager.plugins;
    final activeCount = manager.activePlugins.length;
    final installedIds = <String>{for (final p in plugins) p.id};
    final draftPreview = _showYamlEditor
        ? WebChipYamlParser.parse(
            _yamlSourceController.text,
            filePath: _editingYamlOriginalPath,
            fallbackId: _yamlFileNameController.text.trim().isNotEmpty
                ? _yamlFileNameController.text.trim().replaceAll(
                    RegExp(r'\.ya?ml$', caseSensitive: false),
                    '',
                  )
                : 'draft',
          )
        : null;

    return SettingsSectionCard(
      eyebrow: l10n.webChipsYamlEyebrow(activeCount, plugins.length),
      title: l10n.webChipsYamlTitle,
      description: l10n.webChipsYamlDesc,
      trailing: SettingsButton(
        label: _showYamlEditor ? l10n.commonCancel : l10n.webChipsNewYaml,
        icon: _showYamlEditor ? PolyglotIcons.close : Icons.add_rounded,
        variant: _showYamlEditor
            ? SettingsButtonVariant.quiet
            : SettingsButtonVariant.secondary,
        compact: true,
        onTap: _showYamlEditor ? _closeYamlEditor : _openNewYamlEditor,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Prebuilt one-click starter presets + quiet file/suite utilities
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.webChipsStarterPresets,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 11,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
              SettingsButton(
                label: l10n.webChipsImportYaml,
                icon: Icons.file_upload_outlined,
                variant: SettingsButtonVariant.quiet,
                compact: true,
                tooltip: l10n.webChipsImportYamlTooltip,
                onTap: () => unawaited(_importYamlFiles()),
              ),
              const SizedBox(width: 2),
              SettingsButton(
                label: l10n.webChipsImportSuite,
                icon: Icons.create_new_folder_outlined,
                variant: SettingsButtonVariant.quiet,
                compact: true,
                tooltip: l10n.webChipsImportSuiteTooltip,
                onTap: () => unawaited(_importYamlFolder()),
              ),
              const SizedBox(width: 2),
              SettingsIconButton(
                icon: Icons.refresh_rounded,
                tooltip: l10n.webChipsReloadDiskTooltip,
                compact: true,
                onTap: () => unawaited(manager.loadAll()),
              ),
              const SizedBox(width: 2),
              SettingsIconButton(
                icon: Icons.folder_open_rounded,
                tooltip: l10n.webChipsOpenFolderTooltip(manager.pluginsDirPath),
                compact: true,
                onTap: () => unawaited(_openYamlPluginsFolder()),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final preset in WebChipYamlPresets.starterPresets)
                SettingsFilterChip(
                  label: preset.name,
                  selected: installedIds.contains(preset.id),
                  tooltip: l10n.webChipsStarterPresetTooltip(
                    preset.summary,
                    preset.fileName,
                  ),
                  leading: _ColorSwatchDot(argbs: preset.swatchArgbs),
                  onTap: () => unawaited(_installStarterPreset(preset)),
                ),
            ],
          ),
          if (_yamlStatusBanner != null) ...[
            const SizedBox(height: 10),
            SettingsNoticeBanner(
              message: _yamlStatusBanner!,
              tone: SettingsTone.accent,
              onDismiss: () => setState(() => _yamlStatusBanner = null),
            ),
          ],

          // Inline live YAML editor (tonal recessed form matching Custom URL Rules)
          if (_showYamlEditor) ...[
            const SizedBox(height: 10),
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
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: SettingsTextField(
                          controller: _yamlFileNameController,
                          label: l10n.webChipsPluginFileNameLabel,
                          hintText: 'github-sunset.yaml',
                          mono: true,
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: SettingsStatusBadge(
                          label: draftPreview?.isValid == true
                              ? l10n.webChipsValidYamlBadge
                              : l10n.webChipsCheckYamlBadge,
                          tone: draftPreview?.isValid == true
                              ? SettingsTone.success
                              : SettingsTone.danger,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    l10n.webChipsYamlDefinition,
                    style: PolyglotTypography.uiLabel(
                      colors.textSecondary,
                      size: 11,
                      weight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 5),
                  AnimatedContainer(
                    duration: PolyglotMotion.fast(context),
                    decoration: BoxDecoration(
                      color: colors.bgSubtle,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(
                        color: _yamlSourceFocusNode.hasFocus
                            ? colors.accentPrimary.withValues(alpha: 0.8)
                            : colors.borderSubtle.withValues(alpha: 0.85),
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: TextField(
                      key: const ValueKey<String>('yaml-plugin-source-editor'),
                      controller: _yamlSourceController,
                      focusNode: _yamlSourceFocusNode,
                      minLines: 10,
                      maxLines: 18,
                      keyboardType: TextInputType.multiline,
                      onChanged: (_) => setState(() {}),
                      style: PolyglotTypography.mono(
                        colors.textPrimary,
                        size: 11.5,
                        height: 1.45,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                        hintText: l10n.webChipsYamlEditorHint,
                        hintStyle: PolyglotTypography.mono(
                          colors.textMuted,
                          size: 11.5,
                        ),
                      ),
                    ),
                  ),
                  if (draftPreview != null) ...[
                    const SizedBox(height: 8),
                    if (draftPreview.parseError != null)
                      SettingsNoticeBanner(
                        message: draftPreview.parseError!,
                        tone: SettingsTone.danger,
                      )
                    else
                      Row(
                        children: [
                          _PreviewChipBadge(
                            url: draftPreview.samplePreviewUrl,
                            descriptor: WebChipDescriptor(
                              pluginId: draftPreview.registryId,
                              siteName:
                                  draftPreview.chip.siteName ??
                                  draftPreview.name,
                              label:
                                  draftPreview.chip.siteName ??
                                  draftPreview.name,
                              kindBadge:
                                  draftPreview.chip.badge?.isNotEmpty == true
                                  ? draftPreview.chip.badge
                                  : null,
                              category: WebChipCategory.custom,
                              brandIconId: draftPreview.chip.icon,
                              customIconSvg: draftPreview.chip.iconSvg,
                              preserveCustomIconColors:
                                  draftPreview.chip.preserveIconColors ?? false,
                              inlineStyle: draftPreview.chip,
                              yamlPluginId: draftPreview.id,
                            ),
                            iconPreference: iconPreference,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              draftPreview.buttons.length == 1
                                  ? l10n.webChipsDomainsButtonOne(
                                      draftPreview.match.domains.join(', '),
                                      draftPreview.buttons.length,
                                    )
                                  : l10n.webChipsDomainsButtonMany(
                                      draftPreview.match.domains.join(', '),
                                      draftPreview.buttons.length,
                                    ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.mono(
                                colors.textMuted,
                                size: 10.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      SettingsButton(
                        label: _copiedEditorYaml
                            ? l10n.commonCopied
                            : l10n.webChipsCopyYaml,
                        icon: _copiedEditorYaml
                            ? PolyglotIcons.check
                            : PolyglotIcons.copy,
                        variant: SettingsButtonVariant.quiet,
                        compact: true,
                        onTap: () => unawaited(_copyEditorYaml()),
                      ),
                      const Spacer(),
                      SettingsButton(
                        label: l10n.commonDiscard,
                        variant: SettingsButtonVariant.quiet,
                        compact: true,
                        onTap: _closeYamlEditor,
                      ),
                      const SizedBox(width: 8),
                      SettingsButton(
                        label: l10n.webChipsSaveHotLoad,
                        icon: PolyglotIcons.check,
                        variant: SettingsButtonVariant.primary,
                        compact: true,
                        onTap: () => unawaited(_saveYamlPlugin()),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],

          const SettingsCardDivider(),
          if (plugins.isEmpty)
            Text(
              l10n.webChipsNoYamlInstalled,
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 11.5,
                weight: FontWeight.w400,
              ),
            )
          else ...[
            if (plugins.length >= 2) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      manager.suites.isNotEmpty
                          ? (manager.suites.length == 1
                                ? l10n.webChipsSuiteSummaryOne(
                                    manager.suites.length,
                                    plugins.length,
                                  )
                                : l10n.webChipsSuiteSummaryMany(
                                    manager.suites.length,
                                    plugins.length,
                                  ))
                          : l10n.webChipsPluginsInstalled(plugins.length),
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11,
                      ),
                    ),
                  ),
                  SettingsButton(
                    label: activeCount == plugins.length
                        ? l10n.webChipsDisableAll
                        : l10n.webChipsEnableAll,
                    variant: SettingsButtonVariant.quiet,
                    compact: true,
                    onTap: () => unawaited(
                      manager.setAllEnabled(activeCount != plugins.length),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
            ],
            for (var i = 0; i < manager.suites.length; i++)
              _buildYamlSuiteGroup(
                l10n,
                colors,
                manager,
                manager.suites[i],
                isLast:
                    i == manager.suites.length - 1 &&
                    manager.standalonePlugins.isEmpty,
              ),
            for (var i = 0; i < manager.standalonePlugins.length; i++)
              _buildYamlPluginRow(
                l10n,
                colors,
                manager,
                manager.standalonePlugins[i],
                isLast: i == manager.standalonePlugins.length - 1,
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildYamlSuiteGroup(
    AppLocalizations l10n,
    PolyglotColors colors,
    WebChipYamlPluginManager manager,
    WebChipYamlSuiteGroup suite, {
    required bool isLast,
  }) {
    final expanded = _expandedSuiteIds.contains(suite.id);
    final countLabel = l10n.webChipsActiveCountBadge(
      suite.activeCount,
      suite.totalCount,
    );

    return Container(
      key: ValueKey<String>('yaml-suite-${suite.id}'),
      margin: EdgeInsets.only(bottom: isLast ? 0 : 8),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: suite.hasErrors
              ? colors.statusDanger.withValues(alpha: 0.45)
              : colors.borderSubtle.withValues(alpha: 0.75),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8.5),
            child: Row(
              children: [
                Expanded(
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() {
                        if (expanded) {
                          _expandedSuiteIds.remove(suite.id);
                        } else {
                          _expandedSuiteIds.add(suite.id);
                        }
                      }),
                      child: Opacity(
                        opacity: suite.anyEnabled || suite.hasErrors ? 1.0 : 0.56,
                        child: Row(
                          children: [
                            Icon(
                              expanded
                                  ? Icons.keyboard_arrow_down_rounded
                                  : Icons.keyboard_arrow_right_rounded,
                              size: 16,
                              color: colors.textMuted,
                            ),
                            const SizedBox(width: 4),
                            if (suite.representativeIconPlugin != null)
                              Builder(
                                builder: (ctx) {
                                  final rep = suite.representativeIconPlugin!;
                                  final resolved = rep.chip
                                      .resolvedForBrightness(
                                        isDark: ctx.isDark,
                                      );
                                  return Container(
                                    width: 19,
                                    height: 19,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: colors.bgElevated,
                                      borderRadius: BorderRadius.circular(4.5),
                                      border: Border.all(
                                        color: colors.borderSubtle.withValues(
                                          alpha: 0.7,
                                        ),
                                      ),
                                    ),
                                    child: WebChipIcon(
                                      urlOrHost:
                                          resolved.faviconHost ??
                                          rep.samplePreviewUrl,
                                      customIconSvg: resolved.iconSvg,
                                      preserveCustomIconColors:
                                          resolved.preserveIconColors ?? false,
                                      size: 13,
                                      iconPreference:
                                          WebChipIconPreference.bundledSvgFirst,
                                      overrideColor: resolved.iconArgb != null
                                          ? Color(resolved.iconArgb!)
                                          : Color(suite.swatchArgbs.first),
                                    ),
                                  );
                                },
                              )
                            else if (suite.representativePreviewPlugin != null)
                              Builder(
                                builder: (ctx) {
                                  final rep =
                                      suite.representativePreviewPlugin!;
                                  final resolved = rep.chip
                                      .resolvedForBrightness(
                                        isDark: ctx.isDark,
                                      );
                                  return WebsiteFavicon(
                                    urlOrHost:
                                        resolved.faviconHost ??
                                        rep.samplePreviewUrl,
                                    size: 16,
                                    borderRadius: 4.5,
                                    fallbackWidget: _ColorSwatchDot(
                                      argbs: suite.swatchArgbs,
                                      size: 16,
                                      radius: 4.5,
                                    ),
                                  );
                                },
                              )
                            else
                              _ColorSwatchDot(
                                argbs: suite.swatchArgbs,
                                size: 16,
                                radius: 4.5,
                              ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    suite.name,
                                    style: PolyglotTypography.uiLabel(
                                      colors.textPrimary,
                                      size: 12,
                                      weight: FontWeight.w600,
                                    ),
                                  ),
                                  SettingsStatusBadge(
                                    label: suite.hasErrors
                                        ? l10n.webChipsCheckSuiteBadge
                                        : countLabel,
                                    tone: suite.hasErrors
                                        ? SettingsTone.danger
                                        : (suite.anyEnabled
                                              ? SettingsTone.accent
                                              : SettingsTone.neutral),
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
                const SizedBox(width: 8),
                SettingsToggleSwitch(
                  key: ValueKey<String>('yaml-suite-toggle-${suite.id}'),
                  value: suite.anyEnabled,
                  onChanged: (v) =>
                      unawaited(manager.setSuiteEnabled(suite.id, v)),
                ),
                const SizedBox(width: 4),
                SettingsIconButton(
                  key: ValueKey<String>('yaml-suite-delete-${suite.id}'),
                  icon: PolyglotIcons.close,
                  tooltip: l10n.webChipsDeleteSuiteTooltip(
                    suite.name,
                    suite.totalCount,
                  ),
                  danger: true,
                  compact: true,
                  onTap: () => unawaited(manager.deleteSuite(suite.id)),
                ),
              ],
            ),
          ),
          if (expanded) ...[
            Divider(
              height: 1,
              thickness: 1,
              color: colors.borderSubtle.withValues(alpha: 0.45),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < suite.plugins.length; i++)
                    _buildYamlPluginRow(
                      l10n,
                      colors,
                      manager,
                      suite.plugins[i],
                      isLast: i == suite.plugins.length - 1,
                      nested: true,
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildYamlPluginRow(
    AppLocalizations l10n,
    PolyglotColors colors,
    WebChipYamlPluginManager manager,
    WebChipYamlPlugin plugin, {
    required bool isLast,
    bool nested = false,
  }) {
    final hasError = plugin.parseError != null;
    final domainsText = plugin.match.domains.isNotEmpty
        ? plugin.match.domains.join(', ')
        : (plugin.match.urlRegex ?? l10n.webChipsNoMatcher);

    return Container(
      margin: EdgeInsets.only(bottom: isLast ? 0 : 6),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: nested ? colors.bgSubtle : colors.bgCanvas,
        borderRadius: BorderRadius.circular(nested ? 7 : 8),
        border: Border.all(
          color: hasError
              ? colors.statusDanger.withValues(alpha: 0.45)
              : colors.borderSubtle.withValues(alpha: nested ? 0.5 : 0.7),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      _testerController.text = plugin.samplePreviewUrl;
                      setState(() {});
                    },
                    child: Opacity(
                      opacity: plugin.enabled || hasError ? 1.0 : 0.54,
                      child: Row(
                        children: [
                          if (plugin.chip.iconSvg != null &&
                              plugin.chip.iconSvg!.isNotEmpty)
                            Container(
                              width: 18,
                              height: 18,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: colors.bgElevated,
                                borderRadius: BorderRadius.circular(4.5),
                                border: Border.all(
                                  color: colors.borderSubtle.withValues(
                                    alpha: 0.65,
                                  ),
                                ),
                              ),
                              child: WebChipIcon(
                                urlOrHost: plugin.samplePreviewUrl,
                                customIconSvg: plugin.chip
                                    .resolvedForBrightness(
                                      isDark: context.isDark,
                                    )
                                    .iconSvg,
                                preserveCustomIconColors:
                                    plugin.chip
                                        .resolvedForBrightness(
                                          isDark: context.isDark,
                                        )
                                        .preserveIconColors ??
                                    false,
                                size: 12.5,
                                iconPreference:
                                    WebChipIconPreference.bundledSvgFirst,
                                overrideColor:
                                    plugin.chip
                                            .resolvedForBrightness(
                                              isDark: context.isDark,
                                            )
                                            .iconArgb !=
                                        null
                                    ? Color(
                                        plugin.chip
                                            .resolvedForBrightness(
                                              isDark: context.isDark,
                                            )
                                            .iconArgb!,
                                      )
                                    : Color(plugin.previewSwatchArgbs.first),
                              ),
                            )
                          else
                            WebsiteFavicon(
                              urlOrHost:
                                  plugin.chip
                                      .resolvedForBrightness(
                                        isDark: context.isDark,
                                      )
                                      .faviconHost ??
                                  plugin.samplePreviewUrl,
                              size: 15,
                              borderRadius: 4.5,
                              fallbackWidget: _ColorSwatchDot(
                                argbs: plugin.previewSwatchArgbs,
                                size: 15,
                                radius: 4.5,
                              ),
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
                                      plugin.name,
                                      style: PolyglotTypography.uiLabel(
                                        colors.textPrimary,
                                        size: 12,
                                        weight: FontWeight.w600,
                                      ),
                                    ),
                                    if (hasError)
                                      SettingsStatusBadge(
                                        label: l10n.webChipsInvalidYamlBadge,
                                        tone: SettingsTone.danger,
                                      )
                                    else if (plugin.buttons.isNotEmpty)
                                      SettingsStatusBadge(
                                        label: plugin.buttons.length == 1
                                            ? l10n.webChipsButtonBadgeOne(
                                                plugin.buttons.length,
                                              )
                                            : l10n.webChipsButtonBadgeMany(
                                                plugin.buttons.length,
                                              ),
                                        tone: SettingsTone.accent,
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '$domainsText  ·  ${plugin.fileName}',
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
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SettingsIconButton(
                icon: Icons.edit_outlined,
                tooltip: l10n.webChipsEditYamlTooltip,
                compact: true,
                onTap: () => _openEditYamlEditor(plugin),
              ),
              const SizedBox(width: 6),
              SettingsToggleSwitch(
                value: plugin.enabled,
                onChanged: (v) =>
                    unawaited(manager.setPluginEnabled(plugin.id, v)),
              ),
              const SizedBox(width: 4),
              SettingsIconButton(
                icon: PolyglotIcons.close,
                tooltip: l10n.webChipsDeleteYamlTooltip,
                danger: true,
                compact: true,
                onTap: () => unawaited(manager.deletePlugin(plugin.id)),
              ),
            ],
          ),
          if (hasError) ...[
            const SizedBox(height: 6),
            Text(
              plugin.parseError!,
              style: PolyglotTypography.mono(colors.statusDanger, size: 10.5),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCustomRuleRow(
    AppLocalizations l10n,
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
        ? l10n.webChipsPresetStyleBadge(
            (presetPlugin?.displayName ?? rule.presetId!).toUpperCase(),
          )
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
            tooltip: l10n.webChipsDeleteCustomRuleTooltip,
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
    AppLocalizations l10n,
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
                          label: _categoryLabel(
                            l10n,
                            plugin.category,
                          ).toUpperCase(),
                        ),
                        if (aliases.isNotEmpty)
                          SettingsStatusBadge(
                            label: aliases.length == 1
                                ? l10n.webChipsHostBadgeOne(aliases.length)
                                : l10n.webChipsHostBadgeMany(aliases.length),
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
                      ? l10n.webChipsCloseDomainInputTooltip
                      : l10n.webChipsAddSelfHostedTooltip(plugin.displayName),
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
                    label: l10n.commonAdd,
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

final class _ColorSwatchDot extends StatelessWidget {
  const _ColorSwatchDot({
    required this.argbs,
    this.size = 11,
    this.radius = 999,
  });

  final List<int> argbs;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isGradient = argbs.length >= 2;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: isGradient
            ? null
            : Color(argbs.isNotEmpty ? argbs.first : 0xFF6366F1),
        gradient: isGradient
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [for (final c in argbs) Color(c)],
              )
            : null,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: colors.borderStrong.withValues(alpha: 0.45),
          width: 0.75,
        ),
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
    final l10n = context.l10n;
    final colors = context.colors;
    final isDark = context.isDark;
    final d = descriptor;
    final label =
        d?.label ?? (Uri.tryParse(url)?.host ?? l10n.webChipsInvalidUrl);
    final visuals = ResolvedWebChipInlineVisuals.resolve(
      d?.inlineStyle,
      colors: colors,
      isDark: isDark,
      hovered: false,
      expanded: false,
    );
    final labelStyle = visuals.mono
        ? PolyglotTypography.mono(
            visuals.textColor,
            size: visuals.fontSize,
            weight: visuals.fontWeight,
          )
        : PolyglotTypography.uiLabel(
            visuals.textColor,
            size: visuals.fontSize,
            weight: visuals.fontWeight,
          );

    return Container(
      key: const ValueKey<String>('web-chip-sandbox-preview-badge'),
      constraints: BoxConstraints(maxWidth: visuals.maxWidth),
      padding: EdgeInsets.symmetric(
        horizontal: visuals.hasCustomStyle ? visuals.paddingX : 8,
        vertical: visuals.hasCustomStyle ? visuals.paddingY : 4,
      ),
      decoration: BoxDecoration(
        color: visuals.backgroundColor,
        gradient: visuals.backgroundGradient,
        borderRadius: BorderRadius.circular(
          visuals.hasCustomStyle ? visuals.borderRadius : 6,
        ),
        border: visuals.borderWidth > 0
            ? Border.all(
                color: visuals.borderColor,
                width: visuals.borderWidth,
              )
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (visuals.showIcon) ...[
            WebChipIcon(
              urlOrHost:
                  d?.faviconHostForBrightness(isDark: context.isDark) ?? url,
              brandIconId: d?.brandIconId,
              customIconSvg: d?.customIconSvgForBrightness(
                isDark: context.isDark,
              ),
              preserveCustomIconColors:
                  d?.preserveCustomIconColorsForBrightness(
                    isDark: context.isDark,
                  ) ??
                  false,
              size: 13,
              iconPreference: iconPreference,
              fallbackColor: visuals.iconColor,
              overrideColor: visuals.iconOverrideColor,
            ),
            const SizedBox(width: 5.5),
          ],
          if (visuals.showBadge && d?.kindBadge != null) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1),
              decoration: BoxDecoration(
                color: visuals.badgeBackground,
                borderRadius: BorderRadius.circular(visuals.badgeRadius),
              ),
              child: Text(
                d!.kindBadge!,
                style: PolyglotTypography.monoBadge(
                  visuals.badgeTextColor,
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
              style: labelStyle,
            ),
          ),
          if (visuals.showArrow) ...[
            const SizedBox(width: 4.5),
            Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 13,
              color: visuals.hasCustomStyle
                  ? visuals.arrowColor
                  : colors.textMuted,
            ),
          ],
        ],
      ),
    );
  }
}

final class _PreviewCardStrip extends StatelessWidget {
  const _PreviewCardStrip({
    required this.url,
    required this.descriptor,
    required this.theme,
    required this.actions,
    required this.iconPreference,
  });

  final String url;
  final WebChipDescriptor? descriptor;
  final WebChipCardTheme theme;
  final List<WebChipQuickAction> actions;
  final WebChipIconPreference iconPreference;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final uri = Uri.tryParse(url);
    final siteName =
        descriptor?.siteName ?? uri?.host ?? l10n.webChipsWebsiteFallback;
    final hasTopBar =
        theme.accentShape == WebChipCardAccentShape.topBar &&
        theme.accentColors.isNotEmpty;

    return Container(
      key: const ValueKey<String>('web-chip-sandbox-card-preview'),
      decoration: BoxDecoration(
        color: theme.surfaceGradient == null ? theme.surface : null,
        gradient: theme.surfaceGradient,
        borderRadius: BorderRadius.circular(theme.borderRadius),
        border: theme.borderWidth > 0
            ? Border.all(color: theme.border, width: theme.borderWidth)
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasTopBar)
            Container(
              height: theme.accentThickness,
              decoration: BoxDecoration(
                color: theme.accentColors.length == 1
                    ? theme.accentColors.first
                    : null,
                gradient: theme.accentColors.length > 1
                    ? LinearGradient(colors: theme.accentColors)
                    : null,
              ),
            ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
            decoration: BoxDecoration(
              color: theme.headerGradient == null ? theme.headerBg : null,
              gradient: theme.headerGradient,
            ),
            child: Row(
              children: [
                WebChipIcon(
                  urlOrHost:
                      descriptor?.faviconHostForBrightness(
                        isDark: context.isDark,
                      ) ??
                      url,
                  brandIconId: descriptor?.brandIconId,
                  customIconSvg: descriptor?.customIconSvgForBrightness(
                    isDark: context.isDark,
                  ),
                  preserveCustomIconColors:
                      descriptor?.preserveCustomIconColorsForBrightness(
                        isDark: context.isDark,
                      ) ??
                      false,
                  size: 13,
                  iconPreference: iconPreference,
                  fallbackColor: theme.headerMuted,
                  overrideColor: theme.headerIconColor,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    l10n.webChipsCardPreviewTitle(siteName),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      theme.headerText,
                      size: 11,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  l10n.webChipsThemeBadge(theme.id.toUpperCase()),
                  style: PolyglotTypography.monoBadge(
                    theme.headerMuted,
                    size: 9,
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            color: theme.footerBg,
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (!theme.hideOpenButton)
                  _PreviewActionPill(
                    label: theme.openButtonLabel ?? l10n.commonOpen,
                    theme: theme,
                    primary: true,
                  ),
                for (final action in actions.take(4))
                  _PreviewActionPill(
                    label: action.label,
                    theme: theme,
                    action: action,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

final class _PreviewActionPill extends StatelessWidget {
  const _PreviewActionPill({
    required this.label,
    required this.theme,
    this.primary = false,
    this.action,
  });

  final String label;
  final WebChipCardTheme theme;
  final bool primary;
  final WebChipQuickAction? action;

  @override
  Widget build(BuildContext context) {
    final style = action?.buttonStyle ??
        (primary ? WebChipButtonVisualStyle.primary : theme.buttonStyle);
    final radius = action?.borderRadius ?? theme.buttonRadius;
    final borderWidth = action?.borderWidth ?? theme.buttonBorderWidth;

    LinearGradient? grad;
    if (action?.gradientArgbs != null && action!.gradientArgbs!.length >= 2) {
      grad = buildWebChipLinearGradient(
        WebChipYamlGradientSpec(
          colorArgbs: action!.gradientArgbs!,
          angleDeg: action!.gradientAngleDeg ?? 90,
        ),
      );
    } else if (primary && theme.primaryButtonGradient != null) {
      grad = theme.primaryButtonGradient;
    }

    final Color? bg;
    final Color fg;
    final Color? border;
    if (grad != null) {
      bg = null;
      fg = action?.textArgb != null
          ? Color(action!.textArgb!)
          : (primary
                ? theme.primaryFg
                : Color(
                    WebChipYamlParser.readableForegroundFor(
                      grad.colors.first.toARGB32(),
                    ),
                  ));
      border = action?.borderArgb != null ? Color(action!.borderArgb!) : null;
    } else if (action?.backgroundArgb != null) {
      bg = Color(action!.backgroundArgb!);
      fg = action?.textArgb != null
          ? Color(action!.textArgb!)
          : Color(
              WebChipYamlParser.readableForegroundFor(action!.backgroundArgb!),
            );
      border = action?.borderArgb != null ? Color(action!.borderArgb!) : null;
    } else if (primary ||
        style == WebChipButtonVisualStyle.primary ||
        style == WebChipButtonVisualStyle.filled) {
      bg = theme.primaryBg;
      fg = action?.textArgb != null ? Color(action!.textArgb!) : theme.primaryFg;
      border = action?.borderArgb != null
          ? Color(action!.borderArgb!)
          : theme.primaryButtonBorder;
    } else if (style == WebChipButtonVisualStyle.outlined) {
      bg = Colors.transparent;
      fg = action?.textArgb != null
          ? Color(action!.textArgb!)
          : theme.secondaryFg;
      border = action?.borderArgb != null
          ? Color(action!.borderArgb!)
          : theme.secondaryBorder;
    } else {
      bg = theme.secondaryBg;
      fg = action?.textArgb != null
          ? Color(action!.textArgb!)
          : theme.secondaryFg;
      border = action?.borderArgb != null
          ? Color(action!.borderArgb!)
          : theme.secondaryBorder;
    }

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: theme.buttonPaddingX ?? (primary ? 9 : 7.5),
        vertical: theme.buttonPaddingY ?? 3.5,
      ),
      decoration: BoxDecoration(
        color: bg,
        gradient: grad,
        borderRadius: BorderRadius.circular(radius),
        border: (border != null && borderWidth > 0)
            ? Border.all(color: border, width: borderWidth)
            : null,
      ),
      child: Text(
        label,
        style: PolyglotTypography.uiLabel(
          fg,
          size: 10.5,
          weight: primary ? FontWeight.w600 : FontWeight.w500,
        ),
      ),
    );
  }
}
