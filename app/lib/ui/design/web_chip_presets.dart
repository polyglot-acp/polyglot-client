import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../infra/safe_uri.dart';
import '../../services/app_settings.dart';
import '../../services/web_chip_yaml_plugin.dart';
import '../features/markdown/markdown_perf_cache.dart';

/// Semantic category grouping website chip preset plugins in Settings & docs.
enum WebChipCategory {
  codeHosting('Code Hosting'),
  registriesDocs('Registries & Docs'),
  researchQa('Research & Q&A'),
  socialMedia('Social & Media'),
  designPm('Design & PM'),
  newsMedia('News & Media'),
  custom('Custom Rules');

  const WebChipCategory(this.label);

  final String label;
}

/// Resolved semantic chip metadata returned by a [WebChipPresetPlugin] for a
/// matched web URI.
@immutable
final class WebChipDescriptor {
  const WebChipDescriptor({
    required this.pluginId,
    required this.siteName,
    required this.label,
    required this.category,
    this.compactBadge,
    this.kindBadge,
    this.brandIconId,
    this.faviconHost,
    this.customIconSvg,
    this.preserveCustomIconColors = false,
    this.tooltipSubtitle,
    this.inlineStyle,
    this.yamlPluginId,
    this.basePresetId,
  });

  /// ID of the plugin that produced this descriptor.
  final String pluginId;

  /// Human-readable site/platform name (e.g. `GitHub`, `Figma`, `arXiv`).
  final String siteName;

  /// Semantic label rendered inside bare URL chips and search source pills
  /// (e.g. `eicc27/polyglot#3`, `r/flutterdev · State guide`, `RFC 9110`).
  final String label;

  /// Category of the matching preset plugin.
  final WebChipCategory category;

  /// Concise badge text for titled link inline domain badges (e.g. `GitHub PR #3`,
  /// `Figma Design`, `YouTube @2:05`). Defaults to [siteName] when omitted.
  final String? compactBadge;

  /// Optional crisp pill tag shown beside [label] (e.g. `PR`, `Issue`, `Blob`,
  /// `FigJam`, `Paper`, `RFC`, `Short`).
  final String? kindBadge;

  /// Optional key into `WebChipBrandIcons` for frame-0 offline vector paint.
  final String? brandIconId;

  /// Optional explicit public host (e.g. `aliyun.com`) for live website
  /// favicon lookup authored via YAML `chip.faviconHost`. When omitted,
  /// Polyglot resolves the favicon directly from the matched link URL (with
  /// automatic parent-domain fallback).
  final String? faviconHost;

  /// Optional custom inline SVG markup authored by a YAML plugin (`chip.iconSvg`
  /// or loaded from a relative `chip.iconFile` asset).
  final String? customIconSvg;

  /// When `true`, preserves original multi-color SVG fills instead of tinting
  /// the custom SVG to the chip's monochrome foreground color.
  final bool preserveCustomIconColors;

  /// Optional enriched tooltip header line displayed above the full URL.
  final String? tooltipSubtitle;

  /// Optional inline chip visual style authored in a hot-swappable YAML plugin.
  final WebChipYamlChipStyle? inlineStyle;

  /// Non-null when produced by a hot-swappable [WebChipYamlPlugin].
  final String? yamlPluginId;

  /// Optional underlying built-in preset ID inherited by a YAML plugin (e.g.
  /// `github` or `linear`) so card themes and live actions stay intact.
  final String? basePresetId;

  String get effectiveCompactBadge =>
      (compactBadge != null && compactBadge!.trim().isNotEmpty)
      ? compactBadge!
      : siteName;

  /// Effective custom SVG markup for the active brightness (respects
  /// `chip.light.iconSvg` / `chip.dark.iconSvg` overrides when present).
  String? customIconSvgForBrightness({required bool isDark}) =>
      inlineStyle?.resolvedForBrightness(isDark: isDark).iconSvg ??
      customIconSvg;

  /// Effective favicon host override for the active brightness, if authored.
  String? faviconHostForBrightness({required bool isDark}) =>
      inlineStyle?.resolvedForBrightness(isDark: isDark).faviconHost ??
      faviconHost;

  /// Whether custom SVG fills should be preserved for the active brightness.
  bool preserveCustomIconColorsForBrightness({required bool isDark}) =>
      inlineStyle?.resolvedForBrightness(isDark: isDark).preserveIconColors ??
      preserveCustomIconColors;
}

/// Extension contract for plugging semantic website URI formatters into
/// Polyglot's [WebChipPresetRegistry].
///
/// Mirrors `FilePreviewPlugin` / `PreviewPluginRegistry`: each plugin is pure,
/// stateless, zero-network, and returns `null` when a URI does not belong to it.
abstract class WebChipPresetPlugin {
  const WebChipPresetPlugin();

  /// Unique stable plugin identifier (e.g. `github`, `figma`, `custom:docs`).
  String get id;

  /// Short display name shown in Settings plugin lists.
  String get displayName;

  /// Concise description of the URI patterns formatted by this plugin.
  String get description;

  /// Grouping category for Settings filters.
  WebChipCategory get category;

  /// Match precedence (`1..100`). Higher priority wins when multiple plugins
  /// match the same URI (user custom rules default to `90`).
  int get priority => 50;

  /// Optional bundled SVG brand icon ID (`WebChipBrandIcons`).
  String? get brandIconId => null;

  /// Example hostnames handled by this plugin (displayed in Settings).
  List<String> get sampleDomains => const [];

  /// Whether this plugin was created from a user-defined custom rule.
  bool get isCustom => false;

  /// Whether this built-in plugin supports user-configured self-hosted or
  /// enterprise domain aliases in Settings → Web Chips.
  bool get supportsSelfHostedAliases => false;

  /// Attempts to classify and format [uri] into a [WebChipDescriptor].
  WebChipDescriptor? match(Uri uri);

  /// Attempts to classify and format [uri] assuming its host was already
  /// matched by a user-configured self-hosted alias for this preset.
  WebChipDescriptor? matchAliased(Uri uri, {String? customSiteName}) => null;
}

/// Central pluggable hub resolving web URIs through prioritized
/// [WebChipPresetPlugin]s, per-plugin enable/disable switches, and user-defined
/// custom URL pattern rules.
final class WebChipPresetRegistry extends ChangeNotifier {
  WebChipPresetRegistry({
    Iterable<WebChipPresetPlugin>? initialPlugins,
    bool presetsEnabled = true,
    WebChipIconPreference iconPreference =
        WebChipIconPreference.liveFaviconFirst,
    Set<String> disabledPluginIds = const {},
    List<WebChipCustomRuleConfig> customRules = const [],
  }) : _disabledPluginIds = Set<String>.of(disabledPluginIds) {
    _presetsEnabled = presetsEnabled;
    _iconPreference = iconPreference;
    final seed = initialPlugins ?? builtInPlugins();
    for (final plugin in seed) {
      _builtInPlugins.add(plugin);
    }
    _syncCustomRulePlugins(customRules, notify: false);
  }

  /// App-wide shared registry synced automatically with `SettingsService`.
  static final WebChipPresetRegistry shared = WebChipPresetRegistry();

  final List<WebChipPresetPlugin> _builtInPlugins = <WebChipPresetPlugin>[];
  final List<WebChipPresetPlugin> _externalPlugins = <WebChipPresetPlugin>[];
  final List<CustomRuleWebChipPlugin> _customRulePlugins =
      <CustomRuleWebChipPlugin>[];
  final List<WebChipYamlPresetPlugin> _yamlPlugins =
      <WebChipYamlPresetPlugin>[];
  WebChipYamlHostIndex<WebChipYamlPresetPlugin> _yamlHostIndex =
      WebChipYamlHostIndex<WebChipYamlPresetPlugin>.empty();
  List<WebChipPresetPlugin>? _enabledNonYamlCache;
  final Set<String> _disabledPluginIds;

  bool _presetsEnabled = true;
  WebChipIconPreference _iconPreference =
      WebChipIconPreference.liveFaviconFirst;

  int _revision = 0;
  List<WebChipPresetPlugin>? _sortedPluginsCache;
  List<WebChipPresetPlugin>? _enabledPluginsCache;
  final LruCache<String, ({WebChipDescriptor? descriptor})> _resolveCache =
      LruCache<String, ({WebChipDescriptor? descriptor})>(maxEntries: 512);

  /// Monotonically incremented whenever registry plugins, toggles, or custom
  /// rules change (used by memoized Markdown rows to detect updates in O(1)).
  int get revision => _revision;

  /// Cache observability counters for performance benchmarks.
  int get resolveCacheHits => _resolveCache.hits;
  int get resolveCacheMisses => _resolveCache.misses;

  void _invalidateCaches() {
    _sortedPluginsCache = null;
    _enabledPluginsCache = null;
    _enabledNonYamlCache = null;
    _resolveCache.clear();
    _revision++;
  }

  bool get presetsEnabled => _presetsEnabled;
  WebChipIconPreference get iconPreference => _iconPreference;
  Set<String> get disabledPluginIds =>
      Set<String>.unmodifiable(_disabledPluginIds);

  /// Built-in + registered third-party plugins (excluding user custom rules).
  List<WebChipPresetPlugin> get builtInAndExtensionPlugins =>
      List<WebChipPresetPlugin>.unmodifiable([
        ..._builtInPlugins,
        ..._externalPlugins,
      ]);

  /// All registered plugins (YAML + custom rules + extensions + built-ins),
  /// sorted by descending priority (memoized until plugin registration or
  /// settings mutate).
  List<WebChipPresetPlugin> get allPlugins {
    final cached = _sortedPluginsCache;
    if (cached != null) return cached;
    final combined = <WebChipPresetPlugin>[
      ..._yamlPlugins,
      ..._customRulePlugins,
      ..._externalPlugins,
      ..._builtInPlugins,
    ];
    combined.sort((a, b) => b.priority.compareTo(a.priority));
    return _sortedPluginsCache = List<WebChipPresetPlugin>.unmodifiable(
      combined,
    );
  }

  /// Active hot-swappable YAML preset plugins currently registered.
  List<WebChipYamlPresetPlugin> get yamlPlugins =>
      List<WebChipYamlPresetPlugin>.unmodifiable(_yamlPlugins);

  /// Hot-swaps all registered YAML plugins in one atomic update, invalidating
  /// the resolution cache and incrementing [revision] so open transcripts and
  /// Settings previews repaint immediately without restart.
  void syncYamlPlugins(List<WebChipYamlPlugin> plugins) {
    final active = plugins.where((p) => p.isActive).toList(growable: false);
    _yamlPlugins
      ..clear()
      ..addAll(
        active.map(
          (plugin) => WebChipYamlPresetPlugin(
            plugin,
            resolveBasePreset: _findTargetPresetPlugin,
            resolveBuiltInFallback: _resolveBuiltInDescriptorForYaml,
          ),
        ),
      );
    _yamlHostIndex = WebChipYamlHostIndex<WebChipYamlPresetPlugin>.build(
      _yamlPlugins,
      domainsOf: (p) => p.plugin.match.domains,
      priorityOf: (p) => p.priority,
      idOf: (p) => p.id,
    );
    _invalidateCaches();
    notifyListeners();
  }

  List<WebChipPresetPlugin> get _enabledNonYamlPlugins {
    final cached = _enabledNonYamlCache;
    if (cached != null) return cached;
    if (!_presetsEnabled) {
      return _enabledNonYamlCache = const <WebChipPresetPlugin>[];
    }
    final list = <WebChipPresetPlugin>[
      ..._customRulePlugins,
      ..._externalPlugins,
      ..._builtInPlugins,
    ]..sort((a, b) => b.priority.compareTo(a.priority));
    return _enabledNonYamlCache = List<WebChipPresetPlugin>.unmodifiable(
      list.where((p) => isPluginEnabled(p.id)),
    );
  }

  WebChipDescriptor? _resolveBuiltInDescriptorForYaml(Uri uri) {
    for (final plugin in _builtInPlugins) {
      if (_disabledPluginIds.contains(plugin.id)) continue;
      final candidate = plugin.match(uri);
      if (candidate != null) return candidate;
    }
    return null;
  }

  List<WebChipPresetPlugin> get _enabledSortedPlugins {
    final cached = _enabledPluginsCache;
    if (cached != null) return cached;
    if (!_presetsEnabled) {
      return _enabledPluginsCache = const <WebChipPresetPlugin>[];
    }
    return _enabledPluginsCache = List<WebChipPresetPlugin>.unmodifiable(
      allPlugins.where((p) => isPluginEnabled(p.id)),
    );
  }

  /// Count of currently active (enabled) plugins when [presetsEnabled] is true.
  int get activePluginCount => _enabledSortedPlugins.length;

  bool isPluginEnabled(String pluginId) {
    if (!_presetsEnabled) return false;
    if (_disabledPluginIds.contains(pluginId)) return false;
    for (final custom in _customRulePlugins) {
      if (custom.id == pluginId) {
        if (!custom.config.enabled) return false;
        final targetPreset = custom.config.presetId;
        if (targetPreset != null && _disabledPluginIds.contains(targetPreset)) {
          return false;
        }
        return true;
      }
    }
    return true;
  }

  /// Registers a runtime plugin (replacing any existing plugin with the same ID).
  void register(WebChipPresetPlugin plugin) {
    _externalPlugins.removeWhere((p) => p.id == plugin.id);
    _builtInPlugins.removeWhere((p) => p.id == plugin.id);
    _externalPlugins.add(plugin);
    _invalidateCaches();
    notifyListeners();
  }

  /// Unregisters a plugin by [pluginId].
  void unregister(String pluginId) {
    final before = _externalPlugins.length + _builtInPlugins.length;
    _externalPlugins.removeWhere((p) => p.id == pluginId);
    _builtInPlugins.removeWhere((p) => p.id == pluginId);
    if (_externalPlugins.length + _builtInPlugins.length != before) {
      _invalidateCaches();
      notifyListeners();
    }
  }

  WebChipPresetPlugin? byId(String id) {
    for (final p in allPlugins) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Synchronizes master toggle, icon preference, disabled IDs, and custom
  /// rules from persisted [AppSettings].
  void syncFromSettings(AppSettings settings) {
    final nextDisabled = Set<String>.of(settings.disabledWebChipPlugins);
    final changedSimple =
        _presetsEnabled != settings.webChipPresetsEnabled ||
        _iconPreference != settings.webChipIconPreference ||
        !setEquals(_disabledPluginIds, nextDisabled);

    _presetsEnabled = settings.webChipPresetsEnabled;
    _iconPreference = settings.webChipIconPreference;
    _disabledPluginIds
      ..clear()
      ..addAll(nextDisabled);

    final changedCustom = _syncCustomRulePlugins(
      settings.customWebChipRules,
      notify: false,
    );

    if (changedSimple || changedCustom) {
      _invalidateCaches();
      notifyListeners();
    }
  }

  WebChipPresetPlugin? _findTargetPresetPlugin(String pluginId) {
    for (final p in _externalPlugins) {
      if (p.id == pluginId) return p;
    }
    for (final p in _builtInPlugins) {
      if (p.id == pluginId) return p;
    }
    return null;
  }

  bool _syncCustomRulePlugins(
    List<WebChipCustomRuleConfig> rules, {
    bool notify = true,
  }) {
    final nextConfigs = rules
        .where((r) => r.hostPattern.trim().isNotEmpty)
        .toList(growable: false);
    final currentConfigs = [for (final p in _customRulePlugins) p.config];
    if (listEquals(currentConfigs, nextConfigs)) return false;

    _customRulePlugins
      ..clear()
      ..addAll(
        nextConfigs.map(
          (config) => CustomRuleWebChipPlugin(
            config,
            resolvePreset: _findTargetPresetPlugin,
          ),
        ),
      );
    _invalidateCaches();
    if (notify) notifyListeners();
    return true;
  }

  /// Resolves [uri] against all enabled plugins in priority order, returning
  /// the first matching [WebChipDescriptor] or `null` if unmatched.
  ///
  /// Backed by a bounded 512-entry LRU cache (including negative misses) so
  /// scrolling over URL-heavy transcripts avoids re-running 26+ plugins.
  WebChipDescriptor? resolve(Uri uri) {
    if (!_presetsEnabled) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;
    if (uri.host.trim().isEmpty) return null;

    final cacheKey = uri.toString();
    final cached = _resolveCache.get(cacheKey);
    if (cached != null) return cached.descriptor;

    WebChipDescriptor? matched;
    final yamlCandidates = _yamlHostIndex.candidatesForHost(uri.host);
    final nonYaml = _enabledNonYamlPlugins;

    // Two-pointer priority merge over the O(1) host-filtered YAML candidates
    // and the small fixed built-in/custom list: preserves exact priority
    // ordering while staying O(1) even with 1,000+ installed YAML plugins.
    var yi = 0;
    var ni = 0;
    while (yi < yamlCandidates.length || ni < nonYaml.length) {
      final WebChipPresetPlugin next;
      if (yi < yamlCandidates.length &&
          (ni >= nonYaml.length ||
              yamlCandidates[yi].priority >= nonYaml[ni].priority)) {
        next = yamlCandidates[yi++];
        if (_disabledPluginIds.contains(next.id)) continue;
      } else {
        next = nonYaml[ni++];
      }
      WebChipDescriptor? candidate;
      try {
        candidate = next.match(uri);
      } on Object {
        continue;
      }
      if (candidate != null) {
        matched = candidate;
        break;
      }
    }
    _resolveCache.put(cacheKey, (descriptor: matched));
    return matched;
  }

  /// Convenience helper parsing [rawUrl] before calling [resolve].
  WebChipDescriptor? resolveUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    return resolve(uri);
  }

  /// Default ordered catalog of built-in M4-I website chip plugins.
  static List<WebChipPresetPlugin> builtInPlugins() => const [
    // Code Hosting
    GitHubWebChipPlugin(),
    GitLabWebChipPlugin(),
    BitbucketWebChipPlugin(),
    CodebergWebChipPlugin(),
    HuggingFaceWebChipPlugin(),
    // Registries & Docs
    PubDevWebChipPlugin(),
    NpmWebChipPlugin(),
    PyPiWebChipPlugin(),
    CratesIoWebChipPlugin(),
    PkgGoDevWebChipPlugin(),
    MdnWebChipPlugin(),
    FlutterDartDocsWebChipPlugin(),
    RfcIetfWebChipPlugin(),
    // Research & Q&A
    ArxivWebChipPlugin(),
    StackExchangeWebChipPlugin(),
    WikipediaWebChipPlugin(),
    HackerNewsWebChipPlugin(),
    // Social & Media
    XTwitterWebChipPlugin(),
    RedditWebChipPlugin(),
    YouTubeWebChipPlugin(),
    // Design & PM
    FigmaWebChipPlugin(),
    LinearWebChipPlugin(),
    JiraWebChipPlugin(),
    NotionWebChipPlugin(),
    GoogleWorkspaceWebChipPlugin(),
    // Major News & Tech Media
    MajorNewsWebChipPlugin(),
  ];
}

/// Optional InheritedNotifier scope allowing subtrees and tests to inject a
/// dedicated [WebChipPresetRegistry] instance (defaults to [WebChipPresetRegistry.shared]).
final class WebChipRegistryScope
    extends InheritedNotifier<WebChipPresetRegistry> {
  const WebChipRegistryScope({
    super.key,
    required WebChipPresetRegistry registry,
    required super.child,
  }) : super(notifier: registry);

  static WebChipPresetRegistry of(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<WebChipRegistryScope>();
    return scope?.notifier ?? WebChipPresetRegistry.shared;
  }

  static WebChipPresetRegistry read(BuildContext context) {
    final element = context
        .getElementForInheritedWidgetOfExactType<WebChipRegistryScope>();
    final widget = element?.widget as WebChipRegistryScope?;
    return widget?.notifier ?? WebChipPresetRegistry.shared;
  }
}

// ============================================================================
// Hot-Swappable YAML Web Chip Plugin Adapter
// ============================================================================

/// Adapts a user-authored [WebChipYamlPlugin] into a high-priority
/// [WebChipPresetPlugin].
///
/// When `extends` is not `'none'` and `chip.labelTemplate` is omitted, base
/// semantic formatting (e.g. GitHub `owner/repo#42` + `PR` badge + brand icon)
/// is preserved automatically while layering the YAML plugin's colors,
/// gradients, bounding, badges, and overrides on top.
final class WebChipYamlPresetPlugin extends WebChipPresetPlugin {
  WebChipYamlPresetPlugin(
    this.plugin, {
    this.resolveBasePreset,
    this.resolveBuiltInFallback,
  });

  final WebChipYamlPlugin plugin;
  final WebChipPresetPlugin? Function(String id)? resolveBasePreset;
  final WebChipDescriptor? Function(Uri uri)? resolveBuiltInFallback;

  @override
  String get id => plugin.registryId;

  @override
  String get displayName => plugin.name;

  @override
  String get description => plugin.description.isNotEmpty
      ? plugin.description
      : plugin.match.domains.join(', ');

  @override
  WebChipCategory get category => WebChipCategory.custom;

  @override
  int get priority => plugin.priority;

  @override
  String? get brandIconId => plugin.chip.icon;

  String? get customIconSvg => plugin.chip.iconSvg;

  @override
  List<String> get sampleDomains => plugin.match.domains;

  @override
  bool get isCustom => true;

  @override
  WebChipDescriptor? match(Uri uri) {
    if (!plugin.isActive) return null;
    final matched = plugin.match.matchUri(uri);
    if (matched == null) return null;

    final chip = plugin.chip;
    final rawExtends = plugin.extendsPreset?.trim().toLowerCase();
    WebChipDescriptor? base;
    if (rawExtends != 'none') {
      if (rawExtends != null && rawExtends.isNotEmpty) {
        final target = resolveBasePreset?.call(rawExtends);
        base =
            target?.match(uri) ??
            target?.matchAliased(uri, customSiteName: chip.siteName);
      } else {
        base = resolveBuiltInFallback?.call(uri);
      }
    }

    final host = _normalizeHost(uri.host);
    final segs = _nonEmptySegments(uri);
    final slug = segs.isNotEmpty ? _humanizeSlug(segs.last) : host;
    final siteName = chip.siteName ?? base?.siteName ?? plugin.name;

    final String label;
    if (chip.labelTemplate != null && chip.labelTemplate!.isNotEmpty) {
      final expanded = WebChipYamlPlugin.expandTemplate(
        chip.labelTemplate!,
        uri,
        siteName: siteName,
        title: base?.label,
        pathMatch: matched.pathMatch,
        fragmentMatch: matched.fragmentMatch,
        urlMatch: matched.urlMatch,
      );
      label = expanded.isNotEmpty
          ? _truncate(expanded, 56)
          : (base?.label ?? '$siteName · $slug');
    } else if (base != null) {
      label = base.label;
    } else if (segs.isNotEmpty) {
      label = _truncate('$siteName · $slug', 56);
    } else {
      label = _truncate(siteName, 56);
    }

    final String? kindBadge;
    if (chip.showBadge == false) {
      kindBadge = null;
    } else if (chip.badge != null) {
      kindBadge = chip.badge!.isEmpty ? null : chip.badge;
    } else {
      kindBadge = base?.kindBadge;
    }

    final compactBadge = chip.compactBadge ??
        base?.compactBadge ??
        (kindBadge != null ? '$siteName $kindBadge' : siteName);

    final brandIconId = chip.icon ?? base?.brandIconId;
    final tooltipSubtitle =
        chip.tooltip ??
        base?.tooltipSubtitle ??
        'YAML plugin · ${plugin.name}';

    return WebChipDescriptor(
      pluginId: id,
      siteName: siteName,
      label: label,
      compactBadge: compactBadge,
      kindBadge: kindBadge,
      category: base?.category ?? WebChipCategory.custom,
      brandIconId: brandIconId,
      faviconHost: chip.faviconHost,
      customIconSvg: chip.iconSvg,
      preserveCustomIconColors: chip.preserveIconColors ?? false,
      tooltipSubtitle: tooltipSubtitle,
      inlineStyle: chip,
      yamlPluginId: plugin.id,
      basePresetId: base?.pluginId ??
          (rawExtends != null && rawExtends != 'none' ? rawExtends : null),
    );
  }
}

// ============================================================================
// User-Authored Custom Rule Plugin
// ============================================================================

/// Adapts a persisted [WebChipCustomRuleConfig] into a high-priority
/// [WebChipPresetPlugin] so user rules participate cleanly in the registry.
final class CustomRuleWebChipPlugin extends WebChipPresetPlugin {
  CustomRuleWebChipPlugin(
    this.config, {
    this.resolvePreset,
  });

  final WebChipCustomRuleConfig config;
  final WebChipPresetPlugin? Function(String id)? resolvePreset;

  @override
  String get id => 'custom:${config.id}';

  @override
  String get displayName => config.name;

  @override
  String get description {
    if (config.isPresetAlias) {
      final presetName =
          resolvePreset?.call(config.presetId!)?.displayName ??
          config.presetId!;
      return '${config.hostPattern} → $presetName';
    }
    return config.pathPattern != null
        ? '${config.hostPattern} (${config.pathPattern})'
        : config.hostPattern;
  }

  @override
  WebChipCategory get category => WebChipCategory.custom;

  @override
  int get priority => config.isPresetAlias ? 85 : 90;

  @override
  String get brandIconId {
    if (config.isPresetAlias) {
      return resolvePreset?.call(config.presetId!)?.brandIconId ??
          config.presetId!;
    }
    return 'custom';
  }

  @override
  List<String> get sampleDomains => [config.hostPattern];

  @override
  bool get isCustom => true;

  @override
  WebChipDescriptor? match(Uri uri) {
    if (!config.enabled) return null;
    if (!config.matchesUri(uri)) return null;

    if (config.isPresetAlias) {
      final target = resolvePreset?.call(config.presetId!);
      if (target == null) return null;
      return target.matchAliased(uri, customSiteName: config.siteLabel);
    }

    final host = _normalizeHost(uri.host);
    RegExpMatch? pathMatch;
    final rawPathPattern = config.pathPattern?.trim();
    if (rawPathPattern != null && rawPathPattern.isNotEmpty) {
      try {
        final rx = RegExp(rawPathPattern, caseSensitive: false);
        pathMatch = rx.firstMatch(uri.path);
        if (pathMatch == null) return null;
      } on FormatException {
        return null;
      }
    }

    final segs = _nonEmptySegments(uri);
    final site = config.siteLabel?.trim().isNotEmpty == true
        ? config.siteLabel!.trim()
        : config.name;
    final slug = segs.isNotEmpty ? _humanizeSlug(segs.last) : host;

    String label;
    final tpl = config.labelTemplate?.trim();
    if (tpl != null && tpl.isNotEmpty) {
      label = _expandTemplate(
        tpl,
        host: host,
        site: site,
        segs: segs,
        slug: slug,
        pathMatch: pathMatch,
      );
      if (label.isEmpty) label = '$site · $slug';
    } else if (segs.isNotEmpty) {
      label = '$site · $slug';
    } else {
      label = site;
    }

    return WebChipDescriptor(
      pluginId: id,
      siteName: site,
      label: _truncate(label, 52),
      compactBadge: config.kindBadge != null
          ? '$site ${config.kindBadge}'
          : site,
      kindBadge: config.kindBadge,
      category: WebChipCategory.custom,
      brandIconId: 'custom',
      tooltipSubtitle: 'Custom preset · ${config.name}',
    );
  }

  static String _expandTemplate(
    String template, {
    required String host,
    required String site,
    required List<String> segs,
    required String slug,
    required RegExpMatch? pathMatch,
  }) {
    var out = template
        .replaceAll('{host}', host)
        .replaceAll('{site}', site)
        .replaceAll('{slug}', slug)
        .replaceAll('{last}', segs.isNotEmpty ? segs.last : '');
    for (var i = 0; i < 5; i++) {
      out = out.replaceAll('{seg${i + 1}}', i < segs.length ? segs[i] : '');
    }
    if (pathMatch != null) {
      for (var g = 1; g <= pathMatch.groupCount; g++) {
        out = out.replaceAll('{g$g}', pathMatch.group(g) ?? '');
      }
    }
    return out.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}

// ============================================================================
// Built-in Preset Plugins — Code Hosting
// ============================================================================

/// GitHub PRs, Issues, Commits, Blobs (+ `#L10-L24`), Discussions, Releases,
/// Actions runs, Gists, and repositories.
final class GitHubWebChipPlugin extends WebChipPresetPlugin {
  const GitHubWebChipPlugin();

  @override
  String get id => 'github';
  @override
  String get displayName => 'GitHub';
  @override
  String get description =>
      'PRs, issues, commits, blobs with #L lines, releases, discussions & gists';
  @override
  WebChipCategory get category => WebChipCategory.codeHosting;
  @override
  int get priority => 65;
  @override
  String get brandIconId => 'github';
  @override
  List<String> get sampleDomains => const ['github.com', 'gist.github.com'];
  @override
  bool get supportsSelfHostedAliases => true;

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    if (host == 'gist.github.com') {
      return _matchGist(uri, siteName: 'GitHub');
    }
    if (host != 'github.com') return null;
    return _matchPath(uri);
  }

  @override
  WebChipDescriptor? matchAliased(Uri uri, {String? customSiteName}) {
    final host = _normalizeHost(uri.host);
    final site =
        (customSiteName != null && customSiteName.trim().isNotEmpty)
        ? customSiteName.trim()
        : 'GitHub';
    if (host.startsWith('gist.')) {
      return _matchGist(uri, siteName: site);
    }
    return _matchPath(uri, siteNameOverride: site, aliased: true);
  }

  WebChipDescriptor _matchGist(Uri uri, {required String siteName}) {
    final segs = _nonEmptySegments(uri);
    if (segs.length >= 2) {
      final shortId = segs[1].length > 8 ? segs[1].substring(0, 8) : segs[1];
      return WebChipDescriptor(
        pluginId: id,
        siteName: '$siteName Gist',
        label: '${segs[0]}/$shortId',
        compactBadge: 'Gist',
        kindBadge: 'Gist',
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: '$siteName Gist · ${segs[0]}',
      );
    }
    return WebChipDescriptor(
      pluginId: id,
      siteName: '$siteName Gist',
      label: '$siteName Gist',
      compactBadge: 'Gist',
      kindBadge: 'Gist',
      category: category,
      brandIconId: brandIconId,
    );
  }

  WebChipDescriptor? _matchPath(
    Uri uri, {
    String? siteNameOverride,
    bool aliased = false,
  }) {
    final host = _normalizeHost(uri.host);
    final site =
        (siteNameOverride != null && siteNameOverride.trim().isNotEmpty)
        ? siteNameOverride.trim()
        : 'GitHub';
    final segs = _nonEmptySegments(uri);

    if (segs.length < 2) {
      if (segs.length == 1 && !_githubReservedTop.contains(segs[0])) {
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '@${segs[0]}',
          compactBadge: site,
          category: category,
          brandIconId: brandIconId,
        );
      }
      if (aliased) {
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: segs.isNotEmpty ? segs.first : host,
          compactBadge: site,
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: '$site · $host',
        );
      }
      return null;
    }

    final owner = segs[0];
    if (_githubReservedTop.contains(owner.toLowerCase())) {
      if (!aliased) return null;
      return WebChipDescriptor(
        pluginId: id,
        siteName: site,
        label: _truncate(segs.join('/'), 46),
        compactBadge: site,
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: '$site · $host',
      );
    }
    final repo = segs[1];
    final slug = '$owner/$repo';

    if (segs.length >= 4) {
      final section = segs[2].toLowerCase();
      final target = segs[3];
      if (section == 'pull' && _isDigits(target)) {
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '$slug#$target',
          compactBadge: '$site PR #$target',
          kindBadge: 'PR',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: '$site Pull Request · $slug #$target',
        );
      }
      if (section == 'issues' && _isDigits(target)) {
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '$slug#$target',
          compactBadge: '$site #$target',
          kindBadge: 'Issue',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: '$site Issue · $slug #$target',
        );
      }
      if (section == 'discussions' && _isDigits(target)) {
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '$slug#$target',
          compactBadge: 'Discussion #$target',
          kindBadge: 'Discuss',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: '$site Discussion · $slug #$target',
        );
      }
      if (section == 'commit' && target.length >= 7) {
        final sha = target.substring(0, 7);
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '$slug@$sha',
          compactBadge: 'Commit $sha',
          kindBadge: 'Commit',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: '$site Commit · $slug@$sha',
        );
      }
      if ((section == 'blob' || section == 'tree') && segs.length >= 5) {
        final filePath = segs.sublist(4).join('/');
        final fileName = segs.last;
        final lines = _parseGithubLineRange(uri.fragment);
        final suffix = lines != null ? '#$lines' : '';
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: _truncate('$repo/$fileName$suffix', 48),
          compactBadge: lines != null ? '$fileName#$lines' : '$site $fileName',
          kindBadge: section == 'blob' ? 'Blob' : 'Tree',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: '$site · $slug/$filePath$suffix',
        );
      }
      if (section == 'releases' && target == 'tag' && segs.length >= 5) {
        final tag = safeUriDecodeComponent(segs.sublist(4).join('/'));
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '$repo $tag',
          compactBadge: 'Release $tag',
          kindBadge: 'Release',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: '$site Release · $slug $tag',
        );
      }
      if (section == 'actions' && target == 'runs' && segs.length >= 5) {
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '$repo · Run #${segs[4]}',
          compactBadge: 'Actions',
          kindBadge: 'CI',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: '$site Actions · $slug',
        );
      }
    }

    return WebChipDescriptor(
      pluginId: id,
      siteName: site,
      label: slug,
      compactBadge: '$site · $repo',
      kindBadge: 'Repo',
      category: category,
      brandIconId: brandIconId,
      tooltipSubtitle: '$site Repository · $slug',
    );
  }

  static String? _parseGithubLineRange(String fragment) {
    final m = RegExp(r'^L(\d+)(?:-L?(\d+))?$').firstMatch(fragment.trim());
    if (m == null) return null;
    final start = m.group(1)!;
    final end = m.group(2);
    return end != null ? 'L$start-L$end' : 'L$start';
  }

  static const Set<String> _githubReservedTop = <String>{
    'features',
    'pricing',
    'enterprise',
    'marketplace',
    'explore',
    'topics',
    'trending',
    'collections',
    'events',
    'sponsors',
    'settings',
    'notifications',
    'login',
    'signup',
    'search',
    'orgs',
    'about',
  };
}

/// GitLab Merge Requests, Issues, Commits, Blobs, and Repos.
final class GitLabWebChipPlugin extends WebChipPresetPlugin {
  const GitLabWebChipPlugin();

  @override
  String get id => 'gitlab';
  @override
  String get displayName => 'GitLab';
  @override
  String get description => 'Merge requests (!id), issues, commits & files';
  @override
  WebChipCategory get category => WebChipCategory.codeHosting;
  @override
  int get priority => 62;
  @override
  String get brandIconId => 'gitlab';
  @override
  List<String> get sampleDomains => const ['gitlab.com'];
  @override
  bool get supportsSelfHostedAliases => true;

  static const Set<String> _gitlabSections = <String>{
    'merge_requests',
    'issues',
    'commit',
    'blob',
    'tree',
    'pipelines',
  };

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    if (host != 'gitlab.com' && !host.startsWith('gitlab.')) return null;
    return _matchPath(uri);
  }

  @override
  WebChipDescriptor? matchAliased(Uri uri, {String? customSiteName}) =>
      _matchPath(uri, siteNameOverride: customSiteName, aliased: true);

  WebChipDescriptor? _matchPath(
    Uri uri, {
    String? siteNameOverride,
    bool aliased = false,
  }) {
    final host = _normalizeHost(uri.host);
    final site =
        (siteNameOverride != null && siteNameOverride.trim().isNotEmpty)
        ? siteNameOverride.trim()
        : 'GitLab';
    final segs = _nonEmptySegments(uri);
    if (segs.isEmpty) {
      if (!aliased) return null;
      return WebChipDescriptor(
        pluginId: id,
        siteName: site,
        label: host,
        compactBadge: site,
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: '$site · $host',
      );
    }
    if (segs.length == 1) {
      if (!aliased) return null;
      return WebChipDescriptor(
        pluginId: id,
        siteName: site,
        label: segs.first,
        compactBadge: '$site · ${segs.first}',
        kindBadge: 'Group',
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: '$site · ${segs.first}',
      );
    }

    final dashIdx = segs.indexOf('-');
    late final List<String> projectSegs;
    String? section;
    String? target;
    List<String> restAfterSection = const <String>[];

    if (dashIdx > 0) {
      projectSegs = segs.sublist(0, dashIdx);
      if (dashIdx + 1 < segs.length) section = segs[dashIdx + 1];
      if (dashIdx + 2 < segs.length) {
        target = segs[dashIdx + 2];
        restAfterSection = segs.sublist(dashIdx + 2);
      }
    } else {
      var legacyIdx = -1;
      for (var i = 2; i < segs.length; i++) {
        if (_gitlabSections.contains(segs[i])) {
          legacyIdx = i;
          break;
        }
      }
      if (legacyIdx >= 2) {
        projectSegs = segs.sublist(0, legacyIdx);
        section = segs[legacyIdx];
        if (legacyIdx + 1 < segs.length) {
          target = segs[legacyIdx + 1];
          restAfterSection = segs.sublist(legacyIdx + 1);
        }
      } else {
        projectSegs = segs;
      }
    }

    final projectPath = projectSegs.join('/');
    final projectName = projectSegs.last;

    if (section != null && target != null) {
      if (section == 'merge_requests' && _isDigits(target)) {
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '$projectPath!$target',
          compactBadge: '$site !$target',
          kindBadge: 'MR',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: '$site Merge Request · $projectPath !$target',
        );
      }
      if (section == 'issues' && _isDigits(target)) {
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '$projectPath#$target',
          compactBadge: '$site #$target',
          kindBadge: 'Issue',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: '$site Issue · $projectPath #$target',
        );
      }
      if (section == 'commit' && target.length >= 7) {
        final sha = target.substring(0, 7);
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '$projectName@$sha',
          compactBadge: 'Commit $sha',
          kindBadge: 'Commit',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: '$site Commit · $projectPath@$sha',
        );
      }
      if ((section == 'blob' || section == 'tree') &&
          restAfterSection.length >= 2) {
        final fileName = restAfterSection.last;
        final lineMatch = RegExp(r'^L(\d+(?:-\d+)?)$').firstMatch(uri.fragment);
        final suffix = lineMatch != null ? '#L${lineMatch.group(1)}' : '';
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: _truncate('$projectName/$fileName$suffix', 48),
          compactBadge: '$site $fileName',
          kindBadge: section == 'blob' ? 'Blob' : 'Tree',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: '$site · $projectPath/$fileName$suffix',
        );
      }
      if (section == 'pipelines' && _isDigits(target)) {
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '$projectName · Pipeline #$target',
          compactBadge: '$site CI #$target',
          kindBadge: 'CI',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: '$site Pipeline · $projectPath #$target',
        );
      }
    }

    return WebChipDescriptor(
      pluginId: id,
      siteName: site,
      label: _truncate(projectPath, 46),
      compactBadge: '$site · $projectName',
      kindBadge: 'Repo',
      category: category,
      brandIconId: brandIconId,
      tooltipSubtitle: '$site Repository · $projectPath',
    );
  }
}

/// Bitbucket PRs, Issues, Commits, Source files & Repos.
final class BitbucketWebChipPlugin extends WebChipPresetPlugin {
  const BitbucketWebChipPlugin();

  @override
  String get id => 'bitbucket';
  @override
  String get displayName => 'Bitbucket';
  @override
  String get description => 'Pull requests, commits, issues & source files';
  @override
  WebChipCategory get category => WebChipCategory.codeHosting;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'bitbucket';
  @override
  List<String> get sampleDomains => const ['bitbucket.org'];
  @override
  bool get supportsSelfHostedAliases => true;

  @override
  WebChipDescriptor? match(Uri uri) {
    if (_normalizeHost(uri.host) != 'bitbucket.org') return null;
    return _matchPath(uri);
  }

  @override
  WebChipDescriptor? matchAliased(Uri uri, {String? customSiteName}) =>
      _matchPath(uri, siteNameOverride: customSiteName, aliased: true);

  WebChipDescriptor? _matchPath(
    Uri uri, {
    String? siteNameOverride,
    bool aliased = false,
  }) {
    final host = _normalizeHost(uri.host);
    final site =
        (siteNameOverride != null && siteNameOverride.trim().isNotEmpty)
        ? siteNameOverride.trim()
        : 'Bitbucket';
    final segs = _nonEmptySegments(uri);
    if (segs.length < 2) {
      if (!aliased) return null;
      return WebChipDescriptor(
        pluginId: id,
        siteName: site,
        label: segs.isNotEmpty ? segs.first : host,
        compactBadge: site,
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: '$site · $host',
      );
    }

    // Bitbucket Server / Data Center: /projects/<KEY>/repos/<slug>/...
    final isServer =
        segs.length >= 4 && segs[0] == 'projects' && segs[2] == 'repos';
    final owner = isServer ? segs[1] : segs[0];
    final repo = isServer ? segs[3] : segs[1];
    final slug = '$owner/$repo';
    final sectionIdx = isServer ? 4 : 2;

    if (segs.length >= sectionIdx + 2) {
      final section = segs[sectionIdx];
      final target = segs[sectionIdx + 1];
      if (section == 'pull-requests' && _isDigits(target)) {
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '$slug#$target',
          compactBadge: '$site PR #$target',
          kindBadge: 'PR',
          category: category,
          brandIconId: brandIconId,
        );
      }
      if (section == 'commits' && target.length >= 7) {
        final sha = target.substring(0, 7);
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '$slug@$sha',
          compactBadge: 'Commit $sha',
          kindBadge: 'Commit',
          category: category,
          brandIconId: brandIconId,
        );
      }
      if ((section == 'src' || section == 'browse') &&
          segs.length >= sectionIdx + 2) {
        final fileName = segs.last;
        return WebChipDescriptor(
          pluginId: id,
          siteName: site,
          label: '$repo/$fileName',
          compactBadge: '$site $fileName',
          kindBadge: 'Src',
          category: category,
          brandIconId: brandIconId,
        );
      }
    }
    return WebChipDescriptor(
      pluginId: id,
      siteName: site,
      label: slug,
      compactBadge: site,
      kindBadge: 'Repo',
      category: category,
      brandIconId: brandIconId,
    );
  }
}

/// Codeberg (and self-hosted Forgejo / Gitea) PRs, Issues, Commits, and Repos.
final class CodebergWebChipPlugin extends WebChipPresetPlugin {
  const CodebergWebChipPlugin();

  @override
  String get id => 'codeberg';
  @override
  String get displayName => 'Codeberg';
  @override
  String get description =>
      'Pull requests, issues, commits & repos (Codeberg / Forgejo / Gitea)';
  @override
  WebChipCategory get category => WebChipCategory.codeHosting;
  @override
  int get priority => 58;
  @override
  String get brandIconId => 'codeberg';
  @override
  List<String> get sampleDomains => const ['codeberg.org'];
  @override
  bool get supportsSelfHostedAliases => true;

  @override
  WebChipDescriptor? match(Uri uri) {
    if (_normalizeHost(uri.host) != 'codeberg.org') return null;
    return _matchPath(uri);
  }

  @override
  WebChipDescriptor? matchAliased(Uri uri, {String? customSiteName}) =>
      _matchPath(uri, siteNameOverride: customSiteName, aliased: true);

  WebChipDescriptor? _matchPath(
    Uri uri, {
    String? siteNameOverride,
    bool aliased = false,
  }) {
    final host = _normalizeHost(uri.host);
    final site =
        (siteNameOverride != null && siteNameOverride.trim().isNotEmpty)
        ? siteNameOverride.trim()
        : 'Codeberg';
    final segs = _nonEmptySegments(uri);
    if (segs.length < 2) {
      if (!aliased) return null;
      return WebChipDescriptor(
        pluginId: id,
        siteName: site,
        label: segs.isNotEmpty ? segs.first : host,
        compactBadge: site,
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: '$site · $host',
      );
    }
    final slug = '${segs[0]}/${segs[1]}';
    if (segs.length >= 4 && segs[2] == 'pulls' && _isDigits(segs[3])) {
      return WebChipDescriptor(
        pluginId: id,
        siteName: site,
        label: '$slug#${segs[3]}',
        compactBadge: '$site PR #${segs[3]}',
        kindBadge: 'PR',
        category: category,
        brandIconId: brandIconId,
      );
    }
    if (segs.length >= 4 && segs[2] == 'issues' && _isDigits(segs[3])) {
      return WebChipDescriptor(
        pluginId: id,
        siteName: site,
        label: '$slug#${segs[3]}',
        compactBadge: '$site #${segs[3]}',
        kindBadge: 'Issue',
        category: category,
        brandIconId: brandIconId,
      );
    }
    if (segs.length >= 4 && segs[2] == 'commit' && segs[3].length >= 7) {
      final sha = segs[3].substring(0, 7);
      return WebChipDescriptor(
        pluginId: id,
        siteName: site,
        label: '$slug@$sha',
        compactBadge: 'Commit $sha',
        kindBadge: 'Commit',
        category: category,
        brandIconId: brandIconId,
      );
    }
    if (segs.length >= 5 && segs[2] == 'src') {
      final fileName = segs.last;
      return WebChipDescriptor(
        pluginId: id,
        siteName: site,
        label: '${segs[1]}/$fileName',
        compactBadge: '$site $fileName',
        kindBadge: 'Src',
        category: category,
        brandIconId: brandIconId,
      );
    }
    return WebChipDescriptor(
      pluginId: id,
      siteName: site,
      label: slug,
      compactBadge: site,
      kindBadge: 'Repo',
      category: category,
      brandIconId: brandIconId,
    );
  }
}

/// Hugging Face Models, Datasets, Spaces, and Papers.
final class HuggingFaceWebChipPlugin extends WebChipPresetPlugin {
  const HuggingFaceWebChipPlugin();

  @override
  String get id => 'huggingface';
  @override
  String get displayName => 'Hugging Face';
  @override
  String get description => 'Models, datasets, spaces & papers';
  @override
  WebChipCategory get category => WebChipCategory.codeHosting;
  @override
  int get priority => 62;
  @override
  String get brandIconId => 'huggingface';
  @override
  List<String> get sampleDomains => const ['huggingface.co', 'hf.co'];

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    if (host != 'huggingface.co' && host != 'hf.co') return null;
    final segs = _nonEmptySegments(uri);
    if (segs.isEmpty) return null;

    if (segs[0] == 'datasets' && segs.length >= 2) {
      final name = segs.length >= 3 ? '${segs[1]}/${segs[2]}' : segs[1];
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'Hugging Face',
        label: name,
        compactBadge: 'HF Dataset',
        kindBadge: 'Dataset',
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: 'Hugging Face Dataset · $name',
      );
    }
    if (segs[0] == 'spaces' && segs.length >= 3) {
      final name = '${segs[1]}/${segs[2]}';
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'Hugging Face',
        label: name,
        compactBadge: 'HF Space',
        kindBadge: 'Space',
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: 'Hugging Face Space · $name',
      );
    }
    if (segs[0] == 'papers' && segs.length >= 2) {
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'Hugging Face',
        label: 'hf/${segs[1]}',
        compactBadge: 'HF Paper',
        kindBadge: 'Paper',
        category: category,
        brandIconId: brandIconId,
      );
    }
    if (segs.length >= 2 &&
        segs[0] != 'docs' &&
        segs[0] != 'blog' &&
        segs[0] != 'models') {
      final model = '${segs[0]}/${segs[1]}';
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'Hugging Face',
        label: model,
        compactBadge: 'HF Model',
        kindBadge: 'Model',
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: 'Hugging Face Model · $model',
      );
    }
    return null;
  }
}

// ============================================================================
// Built-in Preset Plugins — Package Registries & Docs
// ============================================================================

final class PubDevWebChipPlugin extends WebChipPresetPlugin {
  const PubDevWebChipPlugin();

  @override
  String get id => 'pub-dev';
  @override
  String get displayName => 'pub.dev';
  @override
  String get description => 'Dart & Flutter packages and versions';
  @override
  WebChipCategory get category => WebChipCategory.registriesDocs;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'pub';
  @override
  List<String> get sampleDomains => const ['pub.dev'];

  @override
  WebChipDescriptor? match(Uri uri) {
    if (_normalizeHost(uri.host) != 'pub.dev') return null;
    final segs = _nonEmptySegments(uri);
    if (segs.length >= 2 && segs[0] == 'packages') {
      final pkg = segs[1];
      final version = segs.length >= 4 && segs[2] == 'versions'
          ? segs[3]
          : null;
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'pub.dev',
        label: version != null ? '$pkg $version' : pkg,
        compactBadge: 'pub.dev · $pkg',
        kindBadge: 'pub',
        category: category,
        brandIconId: brandIconId,
      );
    }
    return null;
  }
}

final class NpmWebChipPlugin extends WebChipPresetPlugin {
  const NpmWebChipPlugin();

  @override
  String get id => 'npm';
  @override
  String get displayName => 'npm';
  @override
  String get description => 'Node & JavaScript packages (@scope/pkg)';
  @override
  WebChipCategory get category => WebChipCategory.registriesDocs;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'npm';
  @override
  List<String> get sampleDomains => const ['npmjs.com'];

  @override
  WebChipDescriptor? match(Uri uri) {
    if (_normalizeHost(uri.host) != 'npmjs.com') return null;
    final segs = _nonEmptySegments(uri);
    if (segs.length >= 2 && segs[0] == 'package') {
      final pkg = segs[1].startsWith('@') && segs.length >= 3
          ? '${segs[1]}/${segs[2]}'
          : segs[1];
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'npm',
        label: pkg,
        compactBadge: 'npm · $pkg',
        kindBadge: 'npm',
        category: category,
        brandIconId: brandIconId,
      );
    }
    return null;
  }
}

final class PyPiWebChipPlugin extends WebChipPresetPlugin {
  const PyPiWebChipPlugin();

  @override
  String get id => 'pypi';
  @override
  String get displayName => 'PyPI';
  @override
  String get description => 'Python packages & releases';
  @override
  WebChipCategory get category => WebChipCategory.registriesDocs;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'pypi';
  @override
  List<String> get sampleDomains => const ['pypi.org'];

  @override
  WebChipDescriptor? match(Uri uri) {
    if (_normalizeHost(uri.host) != 'pypi.org') return null;
    final segs = _nonEmptySegments(uri);
    if (segs.length >= 2 && segs[0] == 'project') {
      final pkg = segs[1];
      final ver = segs.length >= 3 ? segs[2] : null;
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'PyPI',
        label: ver != null ? '$pkg $ver' : pkg,
        compactBadge: 'PyPI · $pkg',
        kindBadge: 'PyPI',
        category: category,
        brandIconId: brandIconId,
      );
    }
    return null;
  }
}

final class CratesIoWebChipPlugin extends WebChipPresetPlugin {
  const CratesIoWebChipPlugin();

  @override
  String get id => 'crates-io';
  @override
  String get displayName => 'crates.io / docs.rs';
  @override
  String get description => 'Rust crates and docs.rs references';
  @override
  WebChipCategory get category => WebChipCategory.registriesDocs;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'crates';
  @override
  List<String> get sampleDomains => const ['crates.io', 'docs.rs'];

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    final segs = _nonEmptySegments(uri);
    if (host == 'crates.io' && segs.length >= 2 && segs[0] == 'crates') {
      final crate = segs[1];
      final ver = segs.length >= 3 ? segs[2] : null;
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'crates.io',
        label: ver != null ? '$crate $ver' : crate,
        compactBadge: 'crate · $crate',
        kindBadge: 'crate',
        category: category,
        brandIconId: brandIconId,
      );
    }
    if (host == 'docs.rs' && segs.isNotEmpty) {
      final crate = segs[0];
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'docs.rs',
        label: crate,
        compactBadge: 'docs.rs · $crate',
        kindBadge: 'docs.rs',
        category: category,
        brandIconId: brandIconId,
      );
    }
    return null;
  }
}

final class PkgGoDevWebChipPlugin extends WebChipPresetPlugin {
  const PkgGoDevWebChipPlugin();

  @override
  String get id => 'pkg-go-dev';
  @override
  String get displayName => 'pkg.go.dev';
  @override
  String get description => 'Go module and package documentation';
  @override
  WebChipCategory get category => WebChipCategory.registriesDocs;
  @override
  int get priority => 58;
  @override
  String get brandIconId => 'go';
  @override
  List<String> get sampleDomains => const ['pkg.go.dev'];

  @override
  WebChipDescriptor? match(Uri uri) {
    if (_normalizeHost(uri.host) != 'pkg.go.dev') return null;
    final segs = _nonEmptySegments(uri);
    if (segs.isEmpty) return null;
    final pkgPath = segs.join('/');
    final symbol = uri.fragment.isNotEmpty ? '#${uri.fragment}' : '';
    return WebChipDescriptor(
      pluginId: id,
      siteName: 'pkg.go.dev',
      label: _truncate('$pkgPath$symbol', 46),
      compactBadge: 'Go · ${segs.last}',
      kindBadge: 'Go',
      category: category,
      brandIconId: brandIconId,
    );
  }
}

final class MdnWebChipPlugin extends WebChipPresetPlugin {
  const MdnWebChipPlugin();

  @override
  String get id => 'mdn';
  @override
  String get displayName => 'MDN Web Docs';
  @override
  String get description => 'Web platform APIs, CSS, HTML & JS references';
  @override
  WebChipCategory get category => WebChipCategory.registriesDocs;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'mdn';
  @override
  List<String> get sampleDomains => const ['developer.mozilla.org'];

  @override
  WebChipDescriptor? match(Uri uri) {
    if (_normalizeHost(uri.host) != 'developer.mozilla.org') return null;
    final segs = _nonEmptySegments(uri);
    final docsIdx = segs.indexOf('docs');
    if (docsIdx < 0 || docsIdx + 1 >= segs.length) return null;
    final topic = segs.sublist(docsIdx + 1);
    final display = topic.length >= 2
        ? '${topic[topic.length - 2]}/${topic.last}'
        : topic.last;
    return WebChipDescriptor(
      pluginId: id,
      siteName: 'MDN',
      label: _truncate(display.replaceAll('_', ' '), 46),
      compactBadge: 'MDN · ${topic.last}',
      kindBadge: 'MDN',
      category: category,
      brandIconId: brandIconId,
      tooltipSubtitle: 'MDN Web Docs · ${topic.join(' / ')}',
    );
  }
}

final class FlutterDartDocsWebChipPlugin extends WebChipPresetPlugin {
  const FlutterDartDocsWebChipPlugin();

  @override
  String get id => 'flutter-dart-docs';
  @override
  String get displayName => 'Flutter & Dart Docs';
  @override
  String get description => 'API classes, guides & SDK references';
  @override
  WebChipCategory get category => WebChipCategory.registriesDocs;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'flutter';
  @override
  List<String> get sampleDomains => const [
    'api.flutter.dev',
    'docs.flutter.dev',
    'api.dart.dev',
    'dart.dev',
  ];

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    final isFlutter =
        host == 'api.flutter.dev' ||
        host == 'docs.flutter.dev' ||
        host == 'flutter.dev';
    final isDart = host == 'api.dart.dev' || host == 'dart.dev';
    if (!isFlutter && !isDart) return null;
    final segs = _nonEmptySegments(uri);
    if (segs.isEmpty) return null;
    final last = segs.last
        .replaceFirst(RegExp(r'-class\.html$'), '')
        .replaceFirst(RegExp(r'-mixin\.html$'), '')
        .replaceFirst(RegExp(r'-extension\.html$'), '')
        .replaceFirst(RegExp(r'\.html$'), '');
    final label = host.startsWith('api.')
        ? last
        : _humanizeSlug(last);
    final site = isFlutter ? 'Flutter' : 'Dart';
    return WebChipDescriptor(
      pluginId: id,
      siteName: '$site Docs',
      label: _truncate(label, 44),
      compactBadge: '$site · ${_truncate(label, 24)}',
      kindBadge: site,
      category: category,
      brandIconId: isFlutter ? 'flutter' : 'pub',
    );
  }
}

final class RfcIetfWebChipPlugin extends WebChipPresetPlugin {
  const RfcIetfWebChipPlugin();

  @override
  String get id => 'rfc-ietf';
  @override
  String get displayName => 'RFC / IETF';
  @override
  String get description => 'Internet standards & RFC section anchors';
  @override
  WebChipCategory get category => WebChipCategory.registriesDocs;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'rfc';
  @override
  List<String> get sampleDomains => const [
    'datatracker.ietf.org',
    'rfc-editor.org',
  ];

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    if (host != 'datatracker.ietf.org' &&
        host != 'rfc-editor.org' &&
        host != 'tools.ietf.org') {
      return null;
    }
    final m = RegExp(r'rfc-?(\d+)', caseSensitive: false).firstMatch(uri.path);
    if (m == null) return null;
    final numStr = m.group(1)!;
    final sectionMatch = RegExp(
      r'section-([\d.]+)',
      caseSensitive: false,
    ).firstMatch(uri.fragment);
    final label = sectionMatch != null
        ? 'RFC $numStr §${sectionMatch.group(1)}'
        : 'RFC $numStr';
    return WebChipDescriptor(
      pluginId: id,
      siteName: 'IETF',
      label: label,
      compactBadge: label,
      kindBadge: 'RFC',
      category: category,
      brandIconId: brandIconId,
    );
  }
}

// ============================================================================
// Built-in Preset Plugins — Research & Q&A
// ============================================================================

final class ArxivWebChipPlugin extends WebChipPresetPlugin {
  const ArxivWebChipPlugin();

  @override
  String get id => 'arxiv';
  @override
  String get displayName => 'arXiv';
  @override
  String get description => 'Preprints (/abs, /pdf, /html) with paper IDs';
  @override
  WebChipCategory get category => WebChipCategory.researchQa;
  @override
  int get priority => 62;
  @override
  String get brandIconId => 'arxiv';
  @override
  List<String> get sampleDomains => const ['arxiv.org'];

  @override
  WebChipDescriptor? match(Uri uri) {
    if (_normalizeHost(uri.host) != 'arxiv.org') return null;
    final segs = _nonEmptySegments(uri);
    if (segs.length < 2) return null;
    final kind = segs[0].toLowerCase();
    if (kind != 'abs' && kind != 'pdf' && kind != 'html') return null;
    final rawId = segs.sublist(1).join('/').replaceFirst(RegExp(r'\.pdf$'), '');
    if (rawId.isEmpty) return null;
    return WebChipDescriptor(
      pluginId: id,
      siteName: 'arXiv',
      label: 'arXiv:$rawId',
      compactBadge: 'arXiv:$rawId',
      kindBadge: kind == 'pdf' ? 'PDF' : 'Paper',
      category: category,
      brandIconId: brandIconId,
      tooltipSubtitle: 'arXiv Preprint · $rawId',
    );
  }
}

final class StackExchangeWebChipPlugin extends WebChipPresetPlugin {
  const StackExchangeWebChipPlugin();

  @override
  String get id => 'stackoverflow';
  @override
  String get displayName => 'Stack Overflow & SE';
  @override
  String get description => 'Questions and accepted answers across Stack Exchange';
  @override
  WebChipCategory get category => WebChipCategory.researchQa;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'stackoverflow';
  @override
  List<String> get sampleDomains => const [
    'stackoverflow.com',
    'stackexchange.com',
  ];

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    final isSo = host == 'stackoverflow.com';
    final isSe =
        host.endsWith('.stackexchange.com') ||
        host == 'superuser.com' ||
        host == 'serverfault.com' ||
        host == 'askubuntu.com';
    if (!isSo && !isSe) return null;
    final segs = _nonEmptySegments(uri);
    if (segs.length >= 2 && (segs[0] == 'questions' || segs[0] == 'q')) {
      final qId = segs[1];
      if (!_isDigits(qId)) return null;
      final title = segs.length >= 3 ? _humanizeSlug(segs[2]) : 'Question #$qId';
      final site = isSo ? 'Stack Overflow' : host.split('.').first;
      return WebChipDescriptor(
        pluginId: id,
        siteName: site,
        label: _truncate(title, 48),
        compactBadge: isSo ? 'SO #$qId' : '$site #$qId',
        kindBadge: 'Q&A',
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: '$site · #$qId',
      );
    }
    return null;
  }
}

final class WikipediaWebChipPlugin extends WebChipPresetPlugin {
  const WikipediaWebChipPlugin();

  @override
  String get id => 'wikipedia';
  @override
  String get displayName => 'Wikipedia';
  @override
  String get description => 'Decoded article titles with language badge';
  @override
  WebChipCategory get category => WebChipCategory.researchQa;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'wikipedia';
  @override
  List<String> get sampleDomains => const ['en.wikipedia.org'];

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    if (!host.endsWith('.wikipedia.org') && host != 'wikipedia.org') {
      return null;
    }
    final segs = _nonEmptySegments(uri);
    if (segs.length < 2 || segs[0] != 'wiki') return null;
    final locale = host.endsWith('.wikipedia.org')
        ? host.split('.').first.toUpperCase()
        : 'WIKI';
    final rawTitle = safeUriDecodeComponent(segs.sublist(1).join('/'));
    final cleanTitle = rawTitle.replaceAll('_', ' ').trim();
    if (cleanTitle.isEmpty) return null;
    return WebChipDescriptor(
      pluginId: id,
      siteName: 'Wikipedia',
      label: _truncate(cleanTitle, 46),
      compactBadge: 'Wikipedia ($locale)',
      kindBadge: locale,
      category: category,
      brandIconId: brandIconId,
      tooltipSubtitle: 'Wikipedia ($locale) · $cleanTitle',
    );
  }
}

final class HackerNewsWebChipPlugin extends WebChipPresetPlugin {
  const HackerNewsWebChipPlugin();

  @override
  String get id => 'hackernews';
  @override
  String get displayName => 'Hacker News';
  @override
  String get description => 'Item threads and discussions';
  @override
  WebChipCategory get category => WebChipCategory.researchQa;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'hackernews';
  @override
  List<String> get sampleDomains => const ['news.ycombinator.com'];

  @override
  WebChipDescriptor? match(Uri uri) {
    if (_normalizeHost(uri.host) != 'news.ycombinator.com') return null;
    final itemId = safeUriQueryParameters(uri)['id'];
    if (itemId != null && _isDigits(itemId)) {
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'Hacker News',
        label: 'HN #$itemId',
        compactBadge: 'HN #$itemId',
        kindBadge: 'HN',
        category: category,
        brandIconId: brandIconId,
      );
    }
    final segs = _nonEmptySegments(uri);
    if (segs.isNotEmpty) {
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'Hacker News',
        label: 'Hacker News · ${segs.first}',
        compactBadge: 'HN',
        kindBadge: 'HN',
        category: category,
        brandIconId: brandIconId,
      );
    }
    return null;
  }
}

// ============================================================================
// Built-in Preset Plugins — Social & Media
// ============================================================================

final class XTwitterWebChipPlugin extends WebChipPresetPlugin {
  const XTwitterWebChipPlugin();

  @override
  String get id => 'x-twitter';
  @override
  String get displayName => 'X / Twitter';
  @override
  String get description => 'Handles and post links (@handle · Post)';
  @override
  WebChipCategory get category => WebChipCategory.socialMedia;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'x';
  @override
  List<String> get sampleDomains => const ['x.com', 'twitter.com'];

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    if (host != 'x.com' && host != 'twitter.com' && host != 'mobile.x.com') {
      return null;
    }
    final segs = _nonEmptySegments(uri);
    if (segs.isEmpty) return null;
    final handle = segs[0];
    if (_xReserved.contains(handle.toLowerCase())) return null;
    if (segs.length >= 3 && segs[1] == 'status' && _isDigits(segs[2])) {
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'X',
        label: '@$handle',
        compactBadge: '@$handle on X',
        kindBadge: 'Post',
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: 'X Post by @$handle',
      );
    }
    return WebChipDescriptor(
      pluginId: id,
      siteName: 'X',
      label: '@$handle',
      compactBadge: '@$handle',
      category: category,
      brandIconId: brandIconId,
    );
  }

  static const Set<String> _xReserved = <String>{
    'home',
    'explore',
    'notifications',
    'messages',
    'search',
    'settings',
    'i',
    'intent',
  };
}

final class RedditWebChipPlugin extends WebChipPresetPlugin {
  const RedditWebChipPlugin();

  @override
  String get id => 'reddit';
  @override
  String get displayName => 'Reddit';
  @override
  String get description => 'Subreddits (r/sub) and cleaned discussion titles';
  @override
  WebChipCategory get category => WebChipCategory.socialMedia;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'reddit';
  @override
  List<String> get sampleDomains => const ['reddit.com', 'old.reddit.com'];

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    if (host != 'reddit.com' &&
        host != 'old.reddit.com' &&
        host != 'np.reddit.com') {
      return null;
    }
    final segs = _nonEmptySegments(uri);
    if (segs.length >= 2 && segs[0] == 'r') {
      final sub = 'r/${segs[1]}';
      if (segs.length >= 5 && segs[2] == 'comments') {
        final title = _humanizeSlug(segs[4]);
        return WebChipDescriptor(
          pluginId: id,
          siteName: 'Reddit',
          label: _truncate('$sub · $title', 50),
          compactBadge: sub,
          kindBadge: 'Post',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: 'Reddit $sub · $title',
        );
      }
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'Reddit',
        label: sub,
        compactBadge: sub,
        category: category,
        brandIconId: brandIconId,
      );
    }
    return null;
  }
}

final class YouTubeWebChipPlugin extends WebChipPresetPlugin {
  const YouTubeWebChipPlugin();

  @override
  String get id => 'youtube';
  @override
  String get displayName => 'YouTube';
  @override
  String get description => 'Videos, Shorts & timestamps (@mm:ss)';
  @override
  WebChipCategory get category => WebChipCategory.socialMedia;
  @override
  int get priority => 62;
  @override
  String get brandIconId => 'youtube';
  @override
  List<String> get sampleDomains => const ['youtube.com', 'youtu.be'];

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    final isYt =
        host == 'youtube.com' ||
        host == 'm.youtube.com' ||
        host == 'music.youtube.com' ||
        host == 'youtu.be';
    if (!isYt) return null;

    final segs = _nonEmptySegments(uri);
    final ts = _formatTimestamp(safeUriQueryParameters(uri)['t']);

    if (host == 'youtu.be' && segs.isNotEmpty) {
      final videoId = segs[0];
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'YouTube',
        label: 'YouTube · $videoId',
        compactBadge: ts != null ? 'YouTube @$ts' : 'YouTube',
        kindBadge: ts != null ? '@$ts' : 'Video',
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: ts != null
            ? 'YouTube video $videoId at $ts'
            : 'YouTube video $videoId',
      );
    }
    if (segs.isNotEmpty && segs[0] == 'watch') {
      final videoId = safeUriQueryParameters(uri)['v'];
      if (videoId != null && videoId.isNotEmpty) {
        return WebChipDescriptor(
          pluginId: id,
          siteName: 'YouTube',
          label: 'YouTube · $videoId',
          compactBadge: ts != null ? 'YouTube @$ts' : 'YouTube',
          kindBadge: ts != null ? '@$ts' : 'Video',
          category: category,
          brandIconId: brandIconId,
          tooltipSubtitle: ts != null
              ? 'YouTube video $videoId at $ts'
              : 'YouTube video $videoId',
        );
      }
    }
    if (segs.length >= 2 && segs[0] == 'shorts') {
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'YouTube',
        label: 'YouTube Short · ${segs[1]}',
        compactBadge: 'YT Short',
        kindBadge: 'Short',
        category: category,
        brandIconId: brandIconId,
      );
    }
    if (segs.isNotEmpty && segs[0].startsWith('@')) {
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'YouTube',
        label: segs[0],
        compactBadge: 'YouTube · ${segs[0]}',
        category: category,
        brandIconId: brandIconId,
      );
    }
    return null;
  }

  static String? _formatTimestamp(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final clean = raw.trim().toLowerCase();
    int totalSeconds;
    if (_isDigits(clean)) {
      totalSeconds = int.parse(clean);
    } else if (RegExp(r'^\d+s$').hasMatch(clean)) {
      totalSeconds = int.parse(clean.substring(0, clean.length - 1));
    } else {
      final m = RegExp(r'^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?$').firstMatch(clean);
      if (m == null) return null;
      final h = int.tryParse(m.group(1) ?? '') ?? 0;
      final min = int.tryParse(m.group(2) ?? '') ?? 0;
      final s = int.tryParse(m.group(3) ?? '') ?? 0;
      totalSeconds = h * 3600 + min * 60 + s;
    }
    if (totalSeconds <= 0) return null;
    final h = totalSeconds ~/ 3600;
    final m = (totalSeconds % 3600) ~/ 60;
    final s = totalSeconds % 60;
    final sec = s.toString().padLeft(2, '0');
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:$sec';
    }
    return '$m:$sec';
  }
}

// ============================================================================
// Built-in Preset Plugins — Design & PM
// ============================================================================

final class FigmaWebChipPlugin extends WebChipPresetPlugin {
  const FigmaWebChipPlugin();

  @override
  String get id => 'figma';
  @override
  String get displayName => 'Figma';
  @override
  String get description => 'Design files, FigJam boards, Slides, Proto & Make';
  @override
  WebChipCategory get category => WebChipCategory.designPm;
  @override
  int get priority => 64;
  @override
  String get brandIconId => 'figma';
  @override
  List<String> get sampleDomains => const ['figma.com'];

  @override
  WebChipDescriptor? match(Uri uri) {
    if (_normalizeHost(uri.host) != 'figma.com') return null;
    final segs = _nonEmptySegments(uri);
    if (segs.length < 2) return null;

    final kind = switch (segs[0].toLowerCase()) {
      'design' || 'file' => 'Design',
      'board' => 'FigJam',
      'slides' => 'Slides',
      'proto' => 'Proto',
      'make' => 'Make',
      'deck' => 'Deck',
      _ => null,
    };
    if (kind == null) return null;

    final title = segs.length >= 3 && segs[2].isNotEmpty
        ? _humanizeSlug(segs[2])
        : 'Figma $kind';
    final nodeId = safeUriQueryParameters(uri)['node-id'];
    final subtitle = nodeId != null && nodeId.isNotEmpty
        ? 'Figma $kind · node $nodeId'
        : 'Figma $kind';
    return WebChipDescriptor(
      pluginId: id,
      siteName: 'Figma',
      label: _truncate(title, 44),
      compactBadge: 'Figma $kind',
      kindBadge: kind,
      category: category,
      brandIconId: brandIconId,
      tooltipSubtitle: subtitle,
    );
  }
}

final class LinearWebChipPlugin extends WebChipPresetPlugin {
  const LinearWebChipPlugin();

  @override
  String get id => 'linear';
  @override
  String get displayName => 'Linear';
  @override
  String get description => 'Issue ticket pills (TEAM-123) and project links';
  @override
  WebChipCategory get category => WebChipCategory.designPm;
  @override
  int get priority => 62;
  @override
  String get brandIconId => 'linear';
  @override
  List<String> get sampleDomains => const ['linear.app'];

  @override
  WebChipDescriptor? match(Uri uri) {
    if (_normalizeHost(uri.host) != 'linear.app') return null;
    final segs = _nonEmptySegments(uri);
    final issueIdx = segs.indexOf('issue');
    if (issueIdx >= 0 && issueIdx + 1 < segs.length) {
      final ticket = segs[issueIdx + 1].toUpperCase();
      final slug = issueIdx + 2 < segs.length
          ? _humanizeSlug(segs[issueIdx + 2])
          : null;
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'Linear',
        label: slug != null ? _truncate(slug, 44) : ticket,
        compactBadge: 'Linear $ticket',
        kindBadge: slug != null ? ticket : 'Linear',
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: slug != null
            ? 'Linear $ticket · $slug'
            : 'Linear $ticket',
      );
    }
    return null;
  }
}

final class JiraWebChipPlugin extends WebChipPresetPlugin {
  const JiraWebChipPlugin();

  @override
  String get id => 'jira';
  @override
  String get displayName => 'Jira';
  @override
  String get description => 'Atlassian Jira ticket pills (PROJ-123)';
  @override
  WebChipCategory get category => WebChipCategory.designPm;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'jira';
  @override
  List<String> get sampleDomains => const ['*.atlassian.net'];
  @override
  bool get supportsSelfHostedAliases => true;

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    if (!host.endsWith('.atlassian.net') && !host.startsWith('jira.')) {
      return null;
    }
    return _matchPath(uri);
  }

  @override
  WebChipDescriptor? matchAliased(Uri uri, {String? customSiteName}) =>
      _matchPath(uri, siteNameOverride: customSiteName, aliased: true);

  WebChipDescriptor? _matchPath(
    Uri uri, {
    String? siteNameOverride,
    bool aliased = false,
  }) {
    final host = _normalizeHost(uri.host);
    final site =
        (siteNameOverride != null && siteNameOverride.trim().isNotEmpty)
        ? siteNameOverride.trim()
        : 'Jira';
    final segs = _nonEmptySegments(uri);
    String? ticket;
    final browseIdx = segs.indexOf('browse');
    if (browseIdx >= 0 && browseIdx + 1 < segs.length) {
      final candidate = segs[browseIdx + 1].toUpperCase();
      if (RegExp(r'^[A-Z][A-Z0-9]+-\d+$').hasMatch(candidate)) {
        ticket = candidate;
      }
    }
    ticket ??= safeUriQueryParameters(uri)['selectedIssue']?.toUpperCase();
    if (ticket == null || !RegExp(r'^[A-Z][A-Z0-9]+-\d+$').hasMatch(ticket)) {
      if (!aliased) return null;
      return WebChipDescriptor(
        pluginId: id,
        siteName: site,
        label: segs.isNotEmpty ? _truncate(_humanizeSlug(segs.last), 44) : host,
        compactBadge: site,
        kindBadge: 'Jira',
        category: category,
        brandIconId: brandIconId,
        tooltipSubtitle: '$site · $host',
      );
    }
    return WebChipDescriptor(
      pluginId: id,
      siteName: site,
      label: ticket,
      compactBadge: '$site $ticket',
      kindBadge: 'Jira',
      category: category,
      brandIconId: brandIconId,
    );
  }
}

final class NotionWebChipPlugin extends WebChipPresetPlugin {
  const NotionWebChipPlugin();

  @override
  String get id => 'notion';
  @override
  String get displayName => 'Notion';
  @override
  String get description => 'Strips trailing 32-char UUIDs for clean page titles';
  @override
  WebChipCategory get category => WebChipCategory.designPm;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'notion';
  @override
  List<String> get sampleDomains => const ['notion.so', '*.notion.site'];

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    if (host != 'notion.so' && !host.endsWith('.notion.site')) return null;
    final segs = _nonEmptySegments(uri);
    if (segs.isEmpty) return null;
    final rawLast = safeUriDecodeComponent(segs.last);
    final stripped = rawLast
        .replaceFirst(RegExp(r'-?[0-9a-fA-F]{32}$'), '')
        .trim();
    final title = stripped.isNotEmpty ? _humanizeSlug(stripped) : 'Notion Page';
    return WebChipDescriptor(
      pluginId: id,
      siteName: 'Notion',
      label: _truncate(title, 46),
      compactBadge: 'Notion',
      kindBadge: 'Page',
      category: category,
      brandIconId: brandIconId,
    );
  }
}

final class GoogleWorkspaceWebChipPlugin extends WebChipPresetPlugin {
  const GoogleWorkspaceWebChipPlugin();

  @override
  String get id => 'google-workspace';
  @override
  String get displayName => 'Google Docs / Drive';
  @override
  String get description => 'Docs, Sheets, Slides, Forms & Drive links';
  @override
  WebChipCategory get category => WebChipCategory.designPm;
  @override
  int get priority => 60;
  @override
  String get brandIconId => 'google-docs';
  @override
  List<String> get sampleDomains => const [
    'docs.google.com',
    'drive.google.com',
  ];

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    final segs = _nonEmptySegments(uri);
    if (host == 'docs.google.com' && segs.isNotEmpty) {
      final first = segs[0].toLowerCase();
      final (label, badge, icon) = switch (first) {
        'document' => ('Google Doc', 'Docs', 'google-docs'),
        'spreadsheets' => ('Google Sheet', 'Sheets', 'google-sheets'),
        'presentation' => ('Google Slides', 'Slides', 'google-slides'),
        'forms' => ('Google Form', 'Forms', 'google-docs'),
        _ => ('Google Workspace', 'Docs', 'google-docs'),
      };
      return WebChipDescriptor(
        pluginId: id,
        siteName: label,
        label: label,
        compactBadge: label,
        kindBadge: badge,
        category: category,
        brandIconId: icon,
      );
    }
    if (host == 'drive.google.com') {
      final isFolder = segs.contains('folders');
      return WebChipDescriptor(
        pluginId: id,
        siteName: 'Google Drive',
        label: isFolder ? 'Google Drive Folder' : 'Google Drive File',
        compactBadge: 'Drive',
        kindBadge: isFolder ? 'Folder' : 'Drive',
        category: category,
        brandIconId: 'google-drive',
      );
    }
    return null;
  }
}

// ============================================================================
// Built-in Preset Plugins — Major News & Tech Media
// ============================================================================

final class MajorNewsWebChipPlugin extends WebChipPresetPlugin {
  const MajorNewsWebChipPlugin();

  @override
  String get id => 'major-news';
  @override
  String get displayName => 'Major News & Tech Media';
  @override
  String get description =>
      'Clean headline slugs for Reuters, Bloomberg, NYT, Verge, TechCrunch, BBC, Nature & more';
  @override
  WebChipCategory get category => WebChipCategory.newsMedia;
  @override
  int get priority => 52;
  @override
  String get brandIconId => 'news';
  @override
  List<String> get sampleDomains => const [
    'reuters.com',
    'bloomberg.com',
    'nytimes.com',
    'theverge.com',
    'techcrunch.com',
    'bbc.com',
  ];

  static const Map<String, String> _publishers = <String, String>{
    'reuters.com': 'Reuters',
    'bloomberg.com': 'Bloomberg',
    'nytimes.com': 'NYTimes',
    'wsj.com': 'WSJ',
    'ft.com': 'FT',
    'bbc.com': 'BBC',
    'bbc.co.uk': 'BBC',
    'theverge.com': 'The Verge',
    'techcrunch.com': 'TechCrunch',
    'arstechnica.com': 'Ars Technica',
    'wired.com': 'Wired',
    'theguardian.com': 'The Guardian',
    'economist.com': 'Economist',
    'nature.com': 'Nature',
    'science.org': 'Science',
    'medium.com': 'Medium',
  };

  @override
  WebChipDescriptor? match(Uri uri) {
    final host = _normalizeHost(uri.host);
    String? publisher = _publishers[host];
    if (publisher == null && host.endsWith('.substack.com')) {
      final sub = host.split('.').first;
      publisher = '${_capitalizeWord(sub)} (Substack)';
    }
    if (publisher == null) {
      for (final entry in _publishers.entries) {
        if (host.endsWith('.${entry.key}')) {
          publisher = entry.value;
          break;
        }
      }
    }
    if (publisher == null) return null;

    final segs = _nonEmptySegments(uri);
    final slug = _extractArticleSlug(segs);
    if (slug == null) {
      return null;
    }

    return WebChipDescriptor(
      pluginId: id,
      siteName: publisher,
      label: _truncate('$publisher · $slug', 52),
      compactBadge: host,
      kindBadge: 'Article',
      category: category,
      brandIconId: brandIconId,
      tooltipSubtitle: '$publisher · $slug',
    );
  }

  static String? _extractArticleSlug(List<String> segs) {
    for (var i = segs.length - 1; i >= 0; i--) {
      final candidate = safeUriDecodeComponent(segs[i])
          .replaceFirst(RegExp(r'\.(?:html?|shtml|php|amp)$', caseSensitive: false), '')
          .replaceFirst(RegExp(r'-\d{4}-\d{2}-\d{2}$'), '')
          .replaceFirst(RegExp(r'-[0-9a-f]{8,}$', caseSensitive: false), '')
          .trim();
      if (candidate.length < 4) continue;
      if (_isDigits(candidate)) continue;
      if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(candidate)) continue;
      if (candidate.contains('-') || candidate.contains('_')) {
        return _humanizeSlug(candidate);
      }
    }
    return null;
  }
}

// ============================================================================
// Pure Formatting Helpers
// ============================================================================

String _normalizeHost(String rawHost) {
  var h = rawHost.trim().toLowerCase();
  while (h.endsWith('.')) {
    h = h.substring(0, h.length - 1);
  }
  if (h.startsWith('www.') && h.split('.').length >= 3) {
    h = h.substring(4);
  }
  return h;
}

List<String> _nonEmptySegments(Uri uri) => safeUriPathSegments(uri)
    .map((s) => s.trim())
    .where((s) => s.isNotEmpty)
    .toList(growable: false);

bool _isDigits(String s) => s.isNotEmpty && RegExp(r'^\d+$').hasMatch(s);

String _humanizeSlug(String raw) {
  final decoded = safeUriDecodeComponent(raw);
  final words = decoded
      .replaceAll(RegExp(r'[-_+]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (words.isEmpty) return raw;
  return words[0].toUpperCase() + words.substring(1);
}

String _capitalizeWord(String word) {
  final trimmed = word.trim();
  if (trimmed.isEmpty) return trimmed;
  return trimmed[0].toUpperCase() + trimmed.substring(1);
}

String _truncate(String value, int maxLen) {
  if (value.length <= maxLen) return value;
  return '${value.substring(0, maxLen - 1)}…';
}
