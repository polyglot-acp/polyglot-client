import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../infra/safe_uri.dart';
import 'web_chip_actions.dart';
import 'web_chip_css_extractor.dart';

/// Color fill mode exposed to YAML Web Chip plugins for inline chips and cards.
enum WebChipColorStyle {
  /// Solid pure fill color with automatic WCAG-readable foreground fallback.
  pure,

  /// Multi-stop linear gradient fill with configurable angle.
  gradient,

  /// Soft translucent surface tint derived from the brand color.
  tinted,

  /// Transparent / subtle surface defined primarily by a crisp accent border.
  outlined,
}

/// Font weight selector for YAML-styled inline chips.
enum WebChipYamlFontWeight { normal, medium, semibold, bold }

/// Card decorative accent geometry selectable from YAML.
enum WebChipYamlAccentShape { none, topBar, leftRail }

/// Card metric bar layout selectable from YAML.
enum WebChipYamlMetricsLayout {
  pills,
  githubDiffBar,
  gitlabPipelineBar,
  packageScoreboard,
  editorialStrip,
}

/// Named prebuilt color & gradient palette exposed as shorthand in YAML
/// (`preset: sunset`, `gradient: ocean`, etc.) and Settings quick-installs.
@immutable
final class WebChipNamedPalette {
  const WebChipNamedPalette({
    required this.id,
    required this.label,
    required this.pureArgb,
    required this.gradientArgbs,
    this.angleDeg = 135,
  });

  final String id;
  final String label;
  final int pureArgb;
  final List<int> gradientArgbs;
  final double angleDeg;
}

/// Multi-stop linear gradient specification (UI-free ARGB colors + angle).
@immutable
final class WebChipYamlGradientSpec {
  const WebChipYamlGradientSpec({
    required this.colorArgbs,
    this.angleDeg = 90,
  });

  final List<int> colorArgbs;
  final double angleDeg;

  @override
  bool operator ==(Object other) =>
      other is WebChipYamlGradientSpec &&
      other.angleDeg == angleDeg &&
      listEquals(other.colorArgbs, colorArgbs);

  @override
  int get hashCode => Object.hash(angleDeg, Object.hashAll(colorArgbs));
}

/// Result of matching a [Uri] against a [WebChipYamlMatchSpec].
@immutable
final class WebChipYamlMatchResult {
  const WebChipYamlMatchResult({
    this.pathMatch,
    this.urlMatch,
    this.fragmentMatch,
  });

  final RegExpMatch? pathMatch;
  final RegExpMatch? urlMatch;
  final RegExpMatch? fragmentMatch;
}

/// Domain, path, fragment, regex, and scheme matching rules for a YAML Web Chip
/// plugin.
@immutable
final class WebChipYamlMatchSpec {
  const WebChipYamlMatchSpec({
    this.domains = const <String>[],
    this.pathPrefix,
    this.pathRegex,
    this.fragmentRegex,
    this.urlRegex,
    this.schemes = const <String>['http', 'https'],
    this.compiledPathRegex,
    this.compiledFragmentRegex,
    this.compiledUrlRegex,
  });

  final List<String> domains;
  final String? pathPrefix;
  final String? pathRegex;
  final String? fragmentRegex;
  final String? urlRegex;
  final List<String> schemes;
  final RegExp? compiledPathRegex;
  final RegExp? compiledFragmentRegex;
  final RegExp? compiledUrlRegex;

  bool get hasMatcher =>
      domains.isNotEmpty ||
      (urlRegex != null && urlRegex!.trim().isNotEmpty);

  /// Normalizes a domain/host entry (strips scheme, path, leading `www.`).
  static String normalizeDomainPattern(String raw) {
    var trimmed = raw.trim().toLowerCase();
    if (trimmed.isEmpty) return '';
    if (trimmed.contains('://')) {
      final parsed = Uri.tryParse(trimmed);
      if (parsed != null && parsed.host.isNotEmpty) {
        trimmed = parsed.host.toLowerCase();
      }
    }
    final slashIdx = trimmed.indexOf('/');
    if (slashIdx >= 0) trimmed = trimmed.substring(0, slashIdx);
    final colonIdx = trimmed.indexOf(':');
    if (colonIdx >= 0) trimmed = trimmed.substring(0, colonIdx);
    if (trimmed.startsWith('www.')) trimmed = trimmed.substring(4);
    return trimmed;
  }

  /// Checks whether [host] (normalized without `www.`) matches [pattern].
  static bool hostMatchesPattern(String host, String pattern) {
    final normalizedHost = normalizeDomainPattern(host);
    final normalizedPattern = normalizeDomainPattern(pattern);
    if (normalizedHost.isEmpty || normalizedPattern.isEmpty) return false;
    if (normalizedPattern == '*') return true;
    if (normalizedPattern.startsWith('*.')) {
      final suffix = normalizedPattern.substring(2);
      return normalizedHost == suffix || normalizedHost.endsWith('.$suffix');
    }
    return normalizedHost == normalizedPattern;
  }

  /// Evaluates [uri] against schemes, domains, path prefix, and regexes.
  WebChipYamlMatchResult? matchUri(Uri uri) {
    if (!hasMatcher) return null;
    final scheme = uri.scheme.toLowerCase();
    if (schemes.isNotEmpty && !schemes.contains(scheme)) return null;

    if (domains.isNotEmpty) {
      final host = uri.host;
      if (host.trim().isEmpty) return null;
      final anyDomain = domains.any((d) => hostMatchesPattern(host, d));
      if (!anyDomain) return null;
    }

    if (pathPrefix != null && pathPrefix!.isNotEmpty) {
      final normalizedPrefix = pathPrefix!.startsWith('/')
          ? pathPrefix!
          : '/${pathPrefix!}';
      if (!uri.path.toLowerCase().startsWith(normalizedPrefix.toLowerCase())) {
        return null;
      }
    }

    RegExpMatch? pathMatch;
    if (compiledPathRegex != null) {
      pathMatch = compiledPathRegex!.firstMatch(uri.path);
      if (pathMatch == null) return null;
    }

    RegExpMatch? fragmentMatch;
    if (compiledFragmentRegex != null) {
      fragmentMatch = compiledFragmentRegex!.firstMatch(uri.fragment);
      if (fragmentMatch == null) return null;
    }

    RegExpMatch? urlMatch;
    if (compiledUrlRegex != null) {
      urlMatch = compiledUrlRegex!.firstMatch(uri.toString());
      if (urlMatch == null) return null;
    }

    return WebChipYamlMatchResult(
      pathMatch: pathMatch,
      fragmentMatch: fragmentMatch,
      urlMatch: urlMatch,
    );
  }
}

/// Inline link / chip appearance, bounding, and labeling rules authored in YAML.
@immutable
final class WebChipYamlChipStyle {
  const WebChipYamlChipStyle({
    this.siteName,
    this.badge,
    this.compactBadge,
    this.labelTemplate,
    this.tooltip,
    this.icon,
    this.faviconHost,
    this.iconSvg,
    this.iconFile,
    this.preserveIconColors,
    this.showIcon,
    this.showBadge,
    this.showArrow,
    this.maxWidth,
    this.backgroundStyle,
    this.presetName,
    this.colorArgb,
    this.backgroundArgb,
    this.hoverBackgroundArgb,
    this.gradient,
    this.textArgb,
    this.hoverTextArgb,
    this.iconArgb,
    this.arrowArgb,
    this.badgeBackgroundArgb,
    this.badgeTextArgb,
    this.badgeRadius,
    this.borderArgb,
    this.hoverBorderArgb,
    this.borderWidth,
    this.borderRadius,
    this.paddingX,
    this.paddingY,
    this.fontSize,
    this.fontWeight,
    this.mono,
    this.lightOverride,
    this.darkOverride,
  });

  final String? siteName;
  final String? badge;
  final String? compactBadge;
  final String? labelTemplate;
  final String? tooltip;
  final String? icon;
  final String? faviconHost;
  final String? iconSvg;
  final String? iconFile;
  final bool? preserveIconColors;
  final bool? showIcon;
  final bool? showBadge;
  final bool? showArrow;
  final double? maxWidth;
  final WebChipColorStyle? backgroundStyle;
  final String? presetName;
  final int? colorArgb;
  final int? backgroundArgb;
  final int? hoverBackgroundArgb;
  final WebChipYamlGradientSpec? gradient;
  final int? textArgb;
  final int? hoverTextArgb;
  final int? iconArgb;
  final int? arrowArgb;
  final int? badgeBackgroundArgb;
  final int? badgeTextArgb;
  final double? badgeRadius;
  final int? borderArgb;
  final int? hoverBorderArgb;
  final double? borderWidth;
  final double? borderRadius;
  final double? paddingX;
  final double? paddingY;
  final double? fontSize;
  final WebChipYamlFontWeight? fontWeight;
  final bool? mono;
  final WebChipYamlChipStyle? lightOverride;
  final WebChipYamlChipStyle? darkOverride;

  bool get hasVisualOverrides =>
      showIcon != null ||
      showBadge != null ||
      showArrow != null ||
      maxWidth != null ||
      backgroundStyle != null ||
      presetName != null ||
      colorArgb != null ||
      backgroundArgb != null ||
      hoverBackgroundArgb != null ||
      gradient != null ||
      textArgb != null ||
      hoverTextArgb != null ||
      iconArgb != null ||
      arrowArgb != null ||
      badgeBackgroundArgb != null ||
      badgeTextArgb != null ||
      badgeRadius != null ||
      borderArgb != null ||
      hoverBorderArgb != null ||
      borderWidth != null ||
      borderRadius != null ||
      paddingX != null ||
      paddingY != null ||
      fontSize != null ||
      fontWeight != null ||
      mono != null ||
      (lightOverride?.hasVisualOverrides ?? false) ||
      (darkOverride?.hasVisualOverrides ?? false);

  /// Merges the active light/dark override on top of base properties.
  WebChipYamlChipStyle resolvedForBrightness({required bool isDark}) {
    final over = isDark ? darkOverride : lightOverride;
    if (over == null) return this;
    return WebChipYamlChipStyle(
      siteName: over.siteName ?? siteName,
      badge: over.badge ?? badge,
      compactBadge: over.compactBadge ?? compactBadge,
      labelTemplate: over.labelTemplate ?? labelTemplate,
      tooltip: over.tooltip ?? tooltip,
      icon: over.icon ?? icon,
      faviconHost: over.faviconHost ?? faviconHost,
      iconSvg: over.iconSvg ?? iconSvg,
      iconFile: over.iconFile ?? iconFile,
      preserveIconColors: over.preserveIconColors ?? preserveIconColors,
      showIcon: over.showIcon ?? showIcon,
      showBadge: over.showBadge ?? showBadge,
      showArrow: over.showArrow ?? showArrow,
      maxWidth: over.maxWidth ?? maxWidth,
      backgroundStyle: over.backgroundStyle ?? backgroundStyle,
      presetName: over.presetName ?? presetName,
      colorArgb: over.colorArgb ?? colorArgb,
      backgroundArgb: over.backgroundArgb ?? backgroundArgb,
      hoverBackgroundArgb: over.hoverBackgroundArgb ?? hoverBackgroundArgb,
      gradient: over.gradient ?? gradient,
      textArgb: over.textArgb ?? textArgb,
      hoverTextArgb: over.hoverTextArgb ?? hoverTextArgb,
      iconArgb: over.iconArgb ?? iconArgb,
      arrowArgb: over.arrowArgb ?? arrowArgb,
      badgeBackgroundArgb: over.badgeBackgroundArgb ?? badgeBackgroundArgb,
      badgeTextArgb: over.badgeTextArgb ?? badgeTextArgb,
      badgeRadius: over.badgeRadius ?? badgeRadius,
      borderArgb: over.borderArgb ?? borderArgb,
      hoverBorderArgb: over.hoverBorderArgb ?? hoverBorderArgb,
      borderWidth: over.borderWidth ?? borderWidth,
      borderRadius: over.borderRadius ?? borderRadius,
      paddingX: over.paddingX ?? paddingX,
      paddingY: over.paddingY ?? paddingY,
      fontSize: over.fontSize ?? fontSize,
      fontWeight: over.fontWeight ?? fontWeight,
      mono: over.mono ?? mono,
    );
  }
}

/// Expanded interactive card styling, bounding, typography, and button defaults
/// authored in YAML.
@immutable
final class WebChipYamlCardStyle {
  const WebChipYamlCardStyle({
    this.backgroundStyle,
    this.presetName,
    this.colorArgb,
    this.surfaceArgb,
    this.surfaceGradient,
    this.headerBackgroundArgb,
    this.headerGradient,
    this.headerTextArgb,
    this.headerMutedArgb,
    this.headerIconArgb,
    this.footerBackgroundArgb,
    this.borderArgb,
    this.borderWidth,
    this.dividerArgb,
    this.borderRadius,
    this.paddingX,
    this.paddingY,
    this.accentShape,
    this.accentArgbs,
    this.accentThickness,
    this.titleArgb,
    this.subtitleArgb,
    this.bodyArgb,
    this.mutedArgb,
    this.serifTitle,
    this.monoTitle,
    this.titleBottomRule,
    this.uppercaseStatus,
    this.solidStatusPill,
    this.metricsLayout,
    this.badgeBackgroundArgb,
    this.badgeTextArgb,
    this.metricBackgroundArgb,
    this.metricBorderArgb,
    this.metricValueArgb,
    this.metricLabelArgb,
    this.statusOkArgb,
    this.statusWarnArgb,
    this.statusDangerArgb,
    this.statusInfoArgb,
    this.statusNeutralArgb,
    this.buttonStyle,
    this.buttonRadius,
    this.buttonBorderWidth,
    this.buttonPaddingX,
    this.buttonPaddingY,
    this.primaryButtonBackgroundArgb,
    this.primaryButtonGradient,
    this.primaryButtonTextArgb,
    this.primaryButtonBorderArgb,
    this.secondaryButtonBackgroundArgb,
    this.secondaryButtonTextArgb,
    this.secondaryButtonBorderArgb,
    this.hideOpenButton,
    this.openButtonLabel,
    this.openButtonIcon,
    this.lightOverride,
    this.darkOverride,
  });

  final WebChipColorStyle? backgroundStyle;
  final String? presetName;
  final int? colorArgb;
  final int? surfaceArgb;
  final WebChipYamlGradientSpec? surfaceGradient;
  final int? headerBackgroundArgb;
  final WebChipYamlGradientSpec? headerGradient;
  final int? headerTextArgb;
  final int? headerMutedArgb;
  final int? headerIconArgb;
  final int? footerBackgroundArgb;
  final int? borderArgb;
  final double? borderWidth;
  final int? dividerArgb;
  final double? borderRadius;
  final double? paddingX;
  final double? paddingY;
  final WebChipYamlAccentShape? accentShape;
  final List<int>? accentArgbs;
  final double? accentThickness;
  final int? titleArgb;
  final int? subtitleArgb;
  final int? bodyArgb;
  final int? mutedArgb;
  final bool? serifTitle;
  final bool? monoTitle;
  final bool? titleBottomRule;
  final bool? uppercaseStatus;
  final bool? solidStatusPill;
  final WebChipYamlMetricsLayout? metricsLayout;
  final int? badgeBackgroundArgb;
  final int? badgeTextArgb;
  final int? metricBackgroundArgb;
  final int? metricBorderArgb;
  final int? metricValueArgb;
  final int? metricLabelArgb;
  final int? statusOkArgb;
  final int? statusWarnArgb;
  final int? statusDangerArgb;
  final int? statusInfoArgb;
  final int? statusNeutralArgb;
  final WebChipButtonVisualStyle? buttonStyle;
  final double? buttonRadius;
  final double? buttonBorderWidth;
  final double? buttonPaddingX;
  final double? buttonPaddingY;
  final int? primaryButtonBackgroundArgb;
  final WebChipYamlGradientSpec? primaryButtonGradient;
  final int? primaryButtonTextArgb;
  final int? primaryButtonBorderArgb;
  final int? secondaryButtonBackgroundArgb;
  final int? secondaryButtonTextArgb;
  final int? secondaryButtonBorderArgb;
  final bool? hideOpenButton;
  final String? openButtonLabel;
  final WebChipActionIcon? openButtonIcon;
  final WebChipYamlCardStyle? lightOverride;
  final WebChipYamlCardStyle? darkOverride;

  bool get hasOverrides =>
      backgroundStyle != null ||
      presetName != null ||
      colorArgb != null ||
      surfaceArgb != null ||
      surfaceGradient != null ||
      headerBackgroundArgb != null ||
      headerGradient != null ||
      headerTextArgb != null ||
      headerMutedArgb != null ||
      headerIconArgb != null ||
      footerBackgroundArgb != null ||
      borderArgb != null ||
      borderWidth != null ||
      dividerArgb != null ||
      borderRadius != null ||
      paddingX != null ||
      paddingY != null ||
      accentShape != null ||
      (accentArgbs != null && accentArgbs!.isNotEmpty) ||
      accentThickness != null ||
      titleArgb != null ||
      subtitleArgb != null ||
      bodyArgb != null ||
      mutedArgb != null ||
      serifTitle != null ||
      monoTitle != null ||
      titleBottomRule != null ||
      uppercaseStatus != null ||
      solidStatusPill != null ||
      metricsLayout != null ||
      badgeBackgroundArgb != null ||
      badgeTextArgb != null ||
      metricBackgroundArgb != null ||
      metricBorderArgb != null ||
      metricValueArgb != null ||
      metricLabelArgb != null ||
      statusOkArgb != null ||
      statusWarnArgb != null ||
      statusDangerArgb != null ||
      statusInfoArgb != null ||
      statusNeutralArgb != null ||
      buttonStyle != null ||
      buttonRadius != null ||
      buttonBorderWidth != null ||
      buttonPaddingX != null ||
      buttonPaddingY != null ||
      primaryButtonBackgroundArgb != null ||
      primaryButtonGradient != null ||
      primaryButtonTextArgb != null ||
      primaryButtonBorderArgb != null ||
      secondaryButtonBackgroundArgb != null ||
      secondaryButtonTextArgb != null ||
      secondaryButtonBorderArgb != null ||
      hideOpenButton != null ||
      openButtonLabel != null ||
      openButtonIcon != null ||
      (lightOverride?.hasOverrides ?? false) ||
      (darkOverride?.hasOverrides ?? false);

  WebChipYamlCardStyle resolvedForBrightness({required bool isDark}) {
    final over = isDark ? darkOverride : lightOverride;
    if (over == null) return this;
    return WebChipYamlCardStyle(
      backgroundStyle: over.backgroundStyle ?? backgroundStyle,
      presetName: over.presetName ?? presetName,
      colorArgb: over.colorArgb ?? colorArgb,
      surfaceArgb: over.surfaceArgb ?? surfaceArgb,
      surfaceGradient: over.surfaceGradient ?? surfaceGradient,
      headerBackgroundArgb: over.headerBackgroundArgb ?? headerBackgroundArgb,
      headerGradient: over.headerGradient ?? headerGradient,
      headerTextArgb: over.headerTextArgb ?? headerTextArgb,
      headerMutedArgb: over.headerMutedArgb ?? headerMutedArgb,
      headerIconArgb: over.headerIconArgb ?? headerIconArgb,
      footerBackgroundArgb: over.footerBackgroundArgb ?? footerBackgroundArgb,
      borderArgb: over.borderArgb ?? borderArgb,
      borderWidth: over.borderWidth ?? borderWidth,
      dividerArgb: over.dividerArgb ?? dividerArgb,
      borderRadius: over.borderRadius ?? borderRadius,
      paddingX: over.paddingX ?? paddingX,
      paddingY: over.paddingY ?? paddingY,
      accentShape: over.accentShape ?? accentShape,
      accentArgbs: over.accentArgbs ?? accentArgbs,
      accentThickness: over.accentThickness ?? accentThickness,
      titleArgb: over.titleArgb ?? titleArgb,
      subtitleArgb: over.subtitleArgb ?? subtitleArgb,
      bodyArgb: over.bodyArgb ?? bodyArgb,
      mutedArgb: over.mutedArgb ?? mutedArgb,
      serifTitle: over.serifTitle ?? serifTitle,
      monoTitle: over.monoTitle ?? monoTitle,
      titleBottomRule: over.titleBottomRule ?? titleBottomRule,
      uppercaseStatus: over.uppercaseStatus ?? uppercaseStatus,
      solidStatusPill: over.solidStatusPill ?? solidStatusPill,
      metricsLayout: over.metricsLayout ?? metricsLayout,
      badgeBackgroundArgb: over.badgeBackgroundArgb ?? badgeBackgroundArgb,
      badgeTextArgb: over.badgeTextArgb ?? badgeTextArgb,
      metricBackgroundArgb: over.metricBackgroundArgb ?? metricBackgroundArgb,
      metricBorderArgb: over.metricBorderArgb ?? metricBorderArgb,
      metricValueArgb: over.metricValueArgb ?? metricValueArgb,
      metricLabelArgb: over.metricLabelArgb ?? metricLabelArgb,
      statusOkArgb: over.statusOkArgb ?? statusOkArgb,
      statusWarnArgb: over.statusWarnArgb ?? statusWarnArgb,
      statusDangerArgb: over.statusDangerArgb ?? statusDangerArgb,
      statusInfoArgb: over.statusInfoArgb ?? statusInfoArgb,
      statusNeutralArgb: over.statusNeutralArgb ?? statusNeutralArgb,
      buttonStyle: over.buttonStyle ?? buttonStyle,
      buttonRadius: over.buttonRadius ?? buttonRadius,
      buttonBorderWidth: over.buttonBorderWidth ?? buttonBorderWidth,
      buttonPaddingX: over.buttonPaddingX ?? buttonPaddingX,
      buttonPaddingY: over.buttonPaddingY ?? buttonPaddingY,
      primaryButtonBackgroundArgb:
          over.primaryButtonBackgroundArgb ?? primaryButtonBackgroundArgb,
      primaryButtonGradient:
          over.primaryButtonGradient ?? primaryButtonGradient,
      primaryButtonTextArgb:
          over.primaryButtonTextArgb ?? primaryButtonTextArgb,
      primaryButtonBorderArgb:
          over.primaryButtonBorderArgb ?? primaryButtonBorderArgb,
      secondaryButtonBackgroundArgb:
          over.secondaryButtonBackgroundArgb ?? secondaryButtonBackgroundArgb,
      secondaryButtonTextArgb:
          over.secondaryButtonTextArgb ?? secondaryButtonTextArgb,
      secondaryButtonBorderArgb:
          over.secondaryButtonBorderArgb ?? secondaryButtonBorderArgb,
      hideOpenButton: over.hideOpenButton ?? hideOpenButton,
      openButtonLabel: over.openButtonLabel ?? openButtonLabel,
      openButtonIcon: over.openButtonIcon ?? openButtonIcon,
    );
  }
}

/// Custom action button authored in a YAML Web Chip plugin.
@immutable
final class WebChipYamlButtonSpec {
  const WebChipYamlButtonSpec({
    required this.id,
    required this.label,
    required this.kind,
    required this.icon,
    required this.payloadTemplate,
    this.tooltip,
    this.style,
    this.backgroundArgb,
    this.gradient,
    this.textArgb,
    this.borderArgb,
    this.borderWidth,
    this.borderRadius,
  });

  final String id;
  final String label;
  final WebChipActionKind kind;
  final WebChipActionIcon icon;
  final String payloadTemplate;
  final String? tooltip;
  final WebChipButtonVisualStyle? style;
  final int? backgroundArgb;
  final WebChipYamlGradientSpec? gradient;
  final int? textArgb;
  final int? borderArgb;
  final double? borderWidth;
  final double? borderRadius;

  WebChipQuickAction instantiate(
    Uri uri, {
    String? title,
    String? siteName,
    RegExpMatch? pathMatch,
    RegExpMatch? fragmentMatch,
    RegExpMatch? urlMatch,
  }) {
    final resolvedLabel = WebChipYamlPlugin.expandTemplate(
      label,
      uri,
      siteName: siteName,
      title: title,
      pathMatch: pathMatch,
      fragmentMatch: fragmentMatch,
      urlMatch: urlMatch,
    );
    final resolvedPayload = WebChipYamlPlugin.expandTemplate(
      payloadTemplate,
      uri,
      siteName: siteName,
      title: title,
      pathMatch: pathMatch,
      fragmentMatch: fragmentMatch,
      urlMatch: urlMatch,
    );
    final resolvedTooltip = tooltip != null
        ? WebChipYamlPlugin.expandTemplate(
            tooltip!,
            uri,
            siteName: siteName,
            title: title,
            pathMatch: pathMatch,
            fragmentMatch: fragmentMatch,
            urlMatch: urlMatch,
          )
        : null;
    return WebChipQuickAction(
      id: id,
      label: resolvedLabel.isEmpty ? label : resolvedLabel,
      tooltip: resolvedTooltip,
      kind: kind,
      icon: icon,
      payload: resolvedPayload,
      buttonStyle: style,
      backgroundArgb: backgroundArgb,
      gradientArgbs: gradient?.colorArgbs,
      gradientAngleDeg: gradient?.angleDeg,
      textArgb: textArgb,
      borderArgb: borderArgb,
      borderWidth: borderWidth,
      borderRadius: borderRadius,
    );
  }
}

/// Complete parsed representation of a hot-swappable YAML Web Chip plugin.
@immutable
final class WebChipYamlPlugin {
  const WebChipYamlPlugin({
    required this.id,
    required this.name,
    required this.match,
    required this.rawYaml,
    this.description = '',
    this.author,
    this.version,
    this.suiteId,
    this.suiteName,
    this.enabled = true,
    this.priority = 95,
    this.extendsPreset,
    this.chip = const WebChipYamlChipStyle(),
    this.card = const WebChipYamlCardStyle(),
    this.buttons = const <WebChipYamlButtonSpec>[],
    this.replaceBuiltInButtons = false,
    this.filePath,
    this.parseError,
  });

  final String id;
  final String name;
  final String description;
  final String? author;
  final String? version;

  /// Optional suite / pack identifier grouping related YAML plugins (e.g.
  /// `aliyun`, `aws`) for batch enable/disable, import, and deletion.
  final String? suiteId;

  /// Optional human-readable suite display name (e.g. `Alibaba Cloud (Aliyun)`).
  final String? suiteName;

  final bool enabled;
  final int priority;

  /// Optional built-in preset ID to inherit base URL formatting from (e.g.
  /// `github`, `linear`), `'none'` to disable inheritance, or `null` to auto-
  /// inherit when `chip.labelTemplate` is omitted.
  final String? extendsPreset;

  final WebChipYamlMatchSpec match;
  final WebChipYamlChipStyle chip;
  final WebChipYamlCardStyle card;
  final List<WebChipYamlButtonSpec> buttons;
  final bool replaceBuiltInButtons;
  final String rawYaml;
  final String? filePath;
  final String? parseError;

  /// Namespaced ID used across all three Web Chip registries so YAML plugins
  /// never collide with built-in plugin IDs.
  String get registryId => 'yaml:$id';

  String get fileName =>
      filePath != null ? p.basename(filePath!) : '$id.yaml';

  bool get isValid => parseError == null && match.hasMatcher;

  bool get isActive => enabled && isValid;

  /// Primary representative preview swatch colors for Settings UI badges.
  List<int> get previewSwatchArgbs {
    if (chip.gradient != null && chip.gradient!.colorArgbs.length >= 2) {
      return chip.gradient!.colorArgbs;
    }
    if (card.headerGradient != null &&
        card.headerGradient!.colorArgbs.length >= 2) {
      return card.headerGradient!.colorArgbs;
    }
    if (card.surfaceGradient != null &&
        card.surfaceGradient!.colorArgbs.length >= 2) {
      return card.surfaceGradient!.colorArgbs;
    }
    if (chip.presetName != null) {
      final preset = WebChipYamlPresets.paletteByName(chip.presetName!);
      if (preset != null) {
        return chip.backgroundStyle == WebChipColorStyle.pure
            ? <int>[preset.pureArgb]
            : preset.gradientArgbs;
      }
    }
    if (card.presetName != null) {
      final preset = WebChipYamlPresets.paletteByName(card.presetName!);
      if (preset != null) return preset.gradientArgbs;
    }
    final single =
        chip.backgroundArgb ??
        chip.colorArgb ??
        chip.borderArgb ??
        card.headerBackgroundArgb ??
        card.primaryButtonBackgroundArgb ??
        card.colorArgb ??
        (card.accentArgbs != null && card.accentArgbs!.isNotEmpty
            ? card.accentArgbs!.first
            : null);
    if (single != null) return <int>[single];
    return const <int>[0xFF6366F1];
  }

  /// Generates a sample test URL from the plugin's matched domains for the
  /// Settings Live Preview Sandbox.
  String get samplePreviewUrl {
    if (match.domains.isEmpty) return 'https://example.com';
    var domain = match.domains.first;
    if (domain == '*') return 'https://github.com/eicc27/polyglot/pull/3';
    if (domain.startsWith('*.')) {
      domain = 'app.${domain.substring(2)}';
    }
    final prefix = (match.pathPrefix != null && match.pathPrefix!.isNotEmpty)
        ? (match.pathPrefix!.startsWith('/')
              ? match.pathPrefix!
              : '/${match.pathPrefix!}')
        : switch (domain) {
            'github.com' => '/eicc27/polyglot/pull/3',
            'gitlab.com' => '/group/project/-/merge_requests/12',
            'linear.app' => '/polyglot/issue/ENG-412/prompt-queue',
            'figma.com' => '/design/5rMMUrca0j/Polyglot-M4',
            'pub.dev' => '/packages/gpt_markdown',
            'npmjs.com' => '/package/typescript',
            'pypi.org' => '/project/pydantic/',
            'arxiv.org' => '/abs/2401.12345',
            _ => '/docs/getting-started',
          };
    return 'https://$domain$prefix';
  }

  /// Expands template placeholders against [uri] and optional regex captures.
  ///
  /// Supported tokens: `{url}`, `{origin}`, `{scheme}`, `{host}`, `{path}`,
  /// `{query}`, `{fragment}`, `{site}`, `{title}`, `{slug}`, `{last}`,
  /// `{seg1}`..`{seg5}`, `{fseg1}`..`{fseg5}` (hash-route segments),
  /// `{q:key}` (query parameter from URI or hash fragment), and `{g1}`..`{g5}`.
  static String expandTemplate(
    String template,
    Uri uri, {
    String? siteName,
    String? title,
    RegExpMatch? pathMatch,
    RegExpMatch? fragmentMatch,
    RegExpMatch? urlMatch,
  }) {
    final host = WebChipYamlMatchSpec.normalizeDomainPattern(uri.host);
    final segs = safeUriPathSegments(uri)
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final last = segs.isNotEmpty ? segs.last : '';
    final slug = segs.isNotEmpty ? _humanizeSlug(last) : host;
    final origin = (uri.scheme == 'http' || uri.scheme == 'https') &&
            uri.host.isNotEmpty
        ? uri.origin
        : '${uri.scheme}://${uri.host}';
    final effectiveSite = (siteName != null && siteName.trim().isNotEmpty)
        ? siteName.trim()
        : host;
    final effectiveTitle = (title != null && title.trim().isNotEmpty)
        ? title.trim()
        : slug;

    // Parse SPA hash-route segments & hash query parameters (e.g. `#/a/b?region=cn-hangzhou`).
    final frag = uri.fragment;
    final fragQIdx = frag.indexOf('?');
    final fragPath = fragQIdx >= 0 ? frag.substring(0, fragQIdx) : frag;
    final fragQuery = fragQIdx >= 0 ? frag.substring(fragQIdx + 1) : '';
    final fsegs = fragPath
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    Map<String, String>? fragQueryParams;
    if (fragQuery.isNotEmpty) {
      try {
        fragQueryParams = Uri.splitQueryString(fragQuery);
      } catch (_) {
        fragQueryParams = null;
      }
    }

    var out = template
        .replaceAll('{url}', uri.toString())
        .replaceAll('{origin}', origin)
        .replaceAll('{scheme}', uri.scheme)
        .replaceAll('{host}', host)
        .replaceAll('{path}', uri.path)
        .replaceAll('{query}', uri.query)
        .replaceAll('{fragment}', uri.fragment)
        .replaceAll('{site}', effectiveSite)
        .replaceAll('{title}', effectiveTitle)
        .replaceAll('{slug}', slug)
        .replaceAll('{last}', last);

    for (var i = 0; i < 5; i++) {
      out = out.replaceAll('{seg${i + 1}}', i < segs.length ? segs[i] : '');
      out = out.replaceAll('{fseg${i + 1}}', i < fsegs.length ? fsegs[i] : '');
    }

    if (out.contains('{q:')) {
      final queryParams = safeUriQueryParameters(uri);
      out = out.replaceAllMapped(
        RegExp(r'\{q:([a-zA-Z0-9_.-]+)\}'),
        (m) {
          final key = m.group(1)!;
          return queryParams[key] ?? fragQueryParams?[key] ?? '';
        },
      );
    }

    final captureMatch = pathMatch ?? fragmentMatch ?? urlMatch;
    if (captureMatch != null) {
      for (var g = 1; g <= captureMatch.groupCount; g++) {
        out = out.replaceAll('{g$g}', captureMatch.group(g) ?? '');
      }
    }
    // Clear any unpopulated capture placeholders cleanly.
    if (out.contains('{g')) {
      out = out.replaceAll(RegExp(r'\{g[1-9]\}'), '');
    }
    return out.replaceAll(RegExp(r'\s+·\s*$'), '').replaceAll(RegExp(r'^\s*·\s+'), '').trim();
  }

  static String _humanizeSlug(String raw) {
    final decoded = safeUriDecodeComponent(raw);
    final cleaned = decoded
        .replaceAll(RegExp(r'\.(html?|md|php|aspx?)$', caseSensitive: false), '')
        .replaceAll(RegExp(r'[-_]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty ? decoded : cleaned;
  }
}

/// Starter YAML preset bundle that users can load in one click from Settings.
@immutable
final class WebChipYamlStarterPreset {
  const WebChipYamlStarterPreset({
    required this.id,
    required this.name,
    required this.summary,
    required this.fileName,
    required this.swatchArgbs,
    required this.yaml,
  });

  final String id;
  final String name;
  final String summary;
  final String fileName;
  final List<int> swatchArgbs;
  final String yaml;
}

/// Built-in named color palettes and one-click starter YAML presets.
abstract final class WebChipYamlPresets {
  static const List<WebChipNamedPalette> namedPalettes = <WebChipNamedPalette>[
    // Polyglot native aerospace accents
    WebChipNamedPalette(
      id: 'supernova',
      label: 'Supernova',
      pureArgb: 0xFFF06428,
      gradientArgbs: <int>[0xFFF06428, 0xFFD94E18],
      angleDeg: 135,
    ),
    WebChipNamedPalette(
      id: 'kapton',
      label: 'Kapton Gold',
      pureArgb: 0xFFD9A45B,
      gradientArgbs: <int>[0xFFD9A45B, 0xFFB57E28],
      angleDeg: 135,
    ),
    WebChipNamedPalette(
      id: 'orbit',
      label: 'NASA Orbit',
      pureArgb: 0xFF4B8BF5,
      gradientArgbs: <int>[0xFF4B8BF5, 0xFF1B56C4],
      angleDeg: 135,
    ),
    WebChipNamedPalette(
      id: 'ion',
      label: 'Ion Cyan',
      pureArgb: 0xFF38BDF8,
      gradientArgbs: <int>[0xFF38BDF8, 0xFF0277BD],
      angleDeg: 135,
    ),
    WebChipNamedPalette(
      id: 'nebula',
      label: 'Nebula Violet',
      pureArgb: 0xFF9B7BFF,
      gradientArgbs: <int>[0xFF9B7BFF, 0xFF6B46E5],
      angleDeg: 135,
    ),
    // Expressive multi-stop gradients & solids
    WebChipNamedPalette(
      id: 'sunset',
      label: 'Sunset',
      pureArgb: 0xFFF97316,
      gradientArgbs: <int>[0xFFF97316, 0xFFEC4899, 0xFF8B5CF6],
      angleDeg: 135,
    ),
    WebChipNamedPalette(
      id: 'ocean',
      label: 'Ocean',
      pureArgb: 0xFF0284C7,
      gradientArgbs: <int>[0xFF0EA5E9, 0xFF2563EB, 0xFF4F46E5],
      angleDeg: 135,
    ),
    WebChipNamedPalette(
      id: 'aurora',
      label: 'Aurora',
      pureArgb: 0xFF10B981,
      gradientArgbs: <int>[0xFF14B8A6, 0xFF10B981, 0xFF06B6D4],
      angleDeg: 120,
    ),
    WebChipNamedPalette(
      id: 'emerald',
      label: 'Emerald',
      pureArgb: 0xFF059669,
      gradientArgbs: <int>[0xFF10B981, 0xFF059669],
      angleDeg: 90,
    ),
    WebChipNamedPalette(
      id: 'cobalt',
      label: 'Cobalt',
      pureArgb: 0xFF2563EB,
      gradientArgbs: <int>[0xFF3B82F6, 0xFF1D4ED8],
      angleDeg: 90,
    ),
    WebChipNamedPalette(
      id: 'violet',
      label: 'Violet',
      pureArgb: 0xFF7C3AED,
      gradientArgbs: <int>[0xFF8B5CF6, 0xFF6D28D9, 0xFF4F46E5],
      angleDeg: 135,
    ),
    WebChipNamedPalette(
      id: 'rose',
      label: 'Rose',
      pureArgb: 0xFFE11D48,
      gradientArgbs: <int>[0xFFFB7185, 0xFFE11D48, 0xFFBE123C],
      angleDeg: 135,
    ),
    WebChipNamedPalette(
      id: 'amber',
      label: 'Amber',
      pureArgb: 0xFFD97706,
      gradientArgbs: <int>[0xFFF59E0B, 0xFFD97706],
      angleDeg: 90,
    ),
    WebChipNamedPalette(
      id: 'crimson',
      label: 'Crimson',
      pureArgb: 0xFFDC2626,
      gradientArgbs: <int>[0xFFEF4444, 0xFFB91C1C],
      angleDeg: 90,
    ),
    WebChipNamedPalette(
      id: 'obsidian',
      label: 'Obsidian',
      pureArgb: 0xFF18181B,
      gradientArgbs: <int>[0xFF27272A, 0xFF18181B],
      angleDeg: 180,
    ),
  ];

  static WebChipNamedPalette? paletteByName(String raw) {
    final key = raw.trim().toLowerCase();
    for (final p in namedPalettes) {
      if (p.id == key) return p;
    }
    return null;
  }

  static const String blankTemplateYaml = '''
id: my-site-theme
name: My Custom Website Style
description: Custom chip color, bounding, card theme, and action buttons.
enabled: true
priority: 95

match:
  domains:
    - example.com
    - "*.example.com"
  # pathPrefix: /docs
  # pathRegex: "^/docs/([^/]+)"

chip:
  # Prebuilt styles: pure | gradient | tinted | outlined
  style: gradient
  # Use a named palette (sunset, ocean, aurora, violet, cobalt, rose, amber, emerald)
  # OR explicit colors / gradient stops:
  gradient:
    colors: ["#2563EB", "#7C3AED"]
    angle: 135
  textColor: "#FFFFFF"
  borderColor: "#44FFFFFF"
  borderWidth: 1
  borderRadius: 999
  paddingX: 9
  paddingY: 3
  maxWidth: 320
  # badge: DOC
  # faviconHost: example.com          # Optional override; defaults to matched URL host
  # iconSvg: '<path d="..."/>'
  # iconFile: icons/brand.svg
  # labelTemplate: "{site} · {slug}"

card:
  borderRadius: 12
  borderWidth: 1.25
  headerGradient:
    colors: ["#1D4ED8", "#6D28D9"]
    angle: 120
  headerText: "#FFFFFF"
  accentShape: topBar
  accentColors: ["#3B82F6", "#8B5CF6"]
  buttonRadius: 8
  buttonBorderWidth: 1
  openButtonLabel: Open Link

replaceBuiltInButtons: false
buttons:
  - id: summarize
    label: Summarize
    icon: sparkle
    action: askAgent
    prompt: "Summarize this page: {url}"
    style: gradient
    gradient: ["#2563EB", "#7C3AED"]
    textColor: "#FFFFFF"
    borderRadius: 999
  - id: copy_md
    label: Copy MD
    icon: copy
    action: copyText
    text: "[{title}]({url})"
    style: outlined
''';

  static const List<WebChipYamlStarterPreset> starterPresets =
      <WebChipYamlStarterPreset>[
    WebChipYamlStarterPreset(
      id: 'github-sunset-gradient',
      name: 'GitHub Sunset',
      summary: 'Gradient pill chip, sunset card header & Ask Agent review CTA',
      fileName: 'github-sunset-gradient.yaml',
      swatchArgbs: <int>[0xFFF97316, 0xFFEC4899, 0xFF8B5CF6],
      yaml: '''
id: github-sunset-gradient
name: GitHub Sunset Gradient
description: Sunset gradient pill chips, rounded bounding, and 1-click Agent Review button for GitHub & GitLab.
enabled: true
priority: 95

match:
  domains:
    - github.com
    - gitlab.com

chip:
  style: gradient
  gradient:
    colors: ["#F97316", "#EC4899", "#8B5CF6"]
    angle: 135
  textColor: "#FFFFFF"
  iconColor: "#FFFFFF"
  arrowColor: "#FDE68A"
  badgeBackground: "#33FFFFFF"
  badgeTextColor: "#FFFFFF"
  borderColor: "#4DFFFFFF"
  borderWidth: 1
  borderRadius: 999
  paddingX: 9
  paddingY: 2.5
  maxWidth: 340

card:
  borderRadius: 14
  borderWidth: 1.25
  headerGradient:
    colors: ["#EA580C", "#DB2777", "#7C3AED"]
    angle: 120
  headerText: "#FFFFFF"
  headerMuted: "#FDE7F3"
  headerIconColor: "#FFFFFF"
  primaryButtonGradient:
    colors: ["#F97316", "#EC4899"]
    angle: 90
  primaryButtonText: "#FFFFFF"
  buttonRadius: 999
  buttonPaddingX: 11
  buttonPaddingY: 5
  openButtonLabel: Open

replaceBuiltInButtons: false
buttons:
  - id: review_with_agent
    label: Review PR
    tooltip: Ask the active agent to review this link
    icon: sparkle
    action: askAgent
    prompt: "Review {url} and list any edge cases, bugs, or suggested fixes."
    style: gradient
    gradient:
      colors: ["#EC4899", "#8B5CF6"]
      angle: 90
    textColor: "#FFFFFF"
    borderRadius: 999
''',
    ),
    WebChipYamlStarterPreset(
      id: 'packages-pure-cobalt',
      name: 'Registries Pure Solid',
      summary: 'Pure cobalt solid chips & quick install-command copy buttons',
      fileName: 'packages-pure-cobalt.yaml',
      swatchArgbs: <int>[0xFF2563EB],
      yaml: '''
id: packages-pure-cobalt
name: Package Registries Pure Cobalt
description: High-contrast pure cobalt solid chips with crisp bounding for pub.dev, npm, and PyPI.
enabled: true
priority: 95

match:
  domains:
    - pub.dev
    - npmjs.com
    - pypi.org

chip:
  style: pure
  color: "#2563EB"
  hoverBackground: "#1D4ED8"
  textColor: "#FFFFFF"
  iconColor: "#FFFFFF"
  badgeBackground: "#2EFFFFFF"
  badgeTextColor: "#FFFFFF"
  borderColor: "#60A5FA"
  borderWidth: 1
  borderRadius: 6
  paddingX: 8
  paddingY: 2.5

card:
  style: pure
  color: "#2563EB"
  borderRadius: 10
  borderWidth: 1.5
  borderColor: "#3B82F6"
  accentShape: leftRail
  accentColors: ["#2563EB", "#38BDF8"]
  accentThickness: 4
  buttonStyle: filled
  buttonRadius: 6
  buttonBorderWidth: 1

replaceBuiltInButtons: false
buttons:
  - id: audit_pkg
    label: Audit Pkg
    tooltip: Ask agent to inspect package health & license
    icon: bolt
    action: askAgent
    prompt: "Check package security, maintenance status, and API fit for {url}"
    style: primary
    background: "#1D4ED8"
    textColor: "#FFFFFF"
''',
    ),
    WebChipYamlStarterPreset(
      id: 'design-neon-outlined',
      name: 'Design & PM Outlined',
      summary: 'Crisp outlined violet bounding for Figma & Linear links',
      fileName: 'design-neon-outlined.yaml',
      swatchArgbs: <int>[0xFF8B5CF6, 0xFF06B6D4],
      yaml: '''
id: design-neon-outlined
name: Design & PM Neon Outlined
description: Outlined bounding with vibrant border highlights for Linear and Figma.
enabled: true
priority: 95

match:
  domains:
    - linear.app
    - figma.com

chip:
  style: outlined
  color: "#8B5CF6"
  borderColor: "#8B5CF6"
  hoverBorderColor: "#06B6D4"
  borderWidth: 1.5
  borderRadius: 8
  paddingX: 8.5
  paddingY: 2.5
  light:
    background: "#F5F3FF"
    textColor: "#5B21B6"
    iconColor: "#7C3AED"
  dark:
    background: "#1E1633"
    textColor: "#DDD6FE"
    iconColor: "#C4B5FD"

card:
  borderRadius: 12
  borderWidth: 1.5
  borderColor: "#7C3AED"
  accentShape: topBar
  accentColors: ["#8B5CF6", "#06B6D4"]
  accentThickness: 3
  buttonStyle: outlined
  buttonRadius: 8
  buttonBorderWidth: 1.25

replaceBuiltInButtons: false
buttons:
  - id: spec_summary
    label: Extract Spec
    icon: sparkle
    action: askAgent
    prompt: "Extract implementation requirements and acceptance criteria from {url}"
    style: outlined
    borderColor: "#8B5CF6"
    textColor: "#A78BFA"
    borderRadius: 8
''',
    ),
    WebChipYamlStarterPreset(
      id: 'research-aurora-kit',
      name: 'Research & Docs Kit',
      summary: 'Aurora gradient accent with Summarize & Copy Citation buttons',
      fileName: 'research-aurora-kit.yaml',
      swatchArgbs: <int>[0xFF14B8A6, 0xFF10B981, 0xFF06B6D4],
      yaml: '''
id: research-aurora-kit
name: Research & Docs Action Kit
description: Aurora tinted chips with serif cards and one-click citation & summary buttons for arXiv, MDN, and Wikipedia.
enabled: true
priority: 95

match:
  domains:
    - arxiv.org
    - developer.mozilla.org
    - "*.wikipedia.org"

chip:
  style: tinted
  preset: aurora
  borderWidth: 1
  borderRadius: 7
  paddingX: 8
  paddingY: 2.5

card:
  preset: aurora
  borderRadius: 12
  serifTitle: true
  titleBottomRule: true
  accentShape: topBar
  accentColors: ["#14B8A6", "#10B981", "#06B6D4"]
  buttonRadius: 7

replaceBuiltInButtons: false
buttons:
  - id: key_takeaways
    label: Key Takeaways
    icon: sparkle
    action: askAgent
    prompt: "Summarize the key findings and practical takeaways from {url}"
    style: gradient
    gradient: aurora
    textColor: "#FFFFFF"
  - id: copy_citation
    label: Cite MD
    icon: copy
    action: copyText
    text: "[{title}]({url})"
    style: tonal
''',
    ),
  ];
}

/// Forgiving YAML parser producing [WebChipYamlPlugin] with structured parse
/// diagnostics instead of throwing uncaught runtime exceptions.
abstract final class WebChipYamlParser {
  static const Map<String, int> _namedColors = <String, int>{
    'transparent': 0x00000000,
    'white': 0xFFFFFFFF,
    'black': 0xFF000000,
    'red': 0xFFEF4444,
    'crimson': 0xFFDC2626,
    'orange': 0xFFF97316,
    'coral': 0xFFFF6B6B,
    'amber': 0xFFF59E0B,
    'gold': 0xFFEAB308,
    'yellow': 0xFFFACC15,
    'lime': 0xFF84CC16,
    'green': 0xFF22C55E,
    'emerald': 0xFF10B981,
    'teal': 0xFF14B8A6,
    'cyan': 0xFF06B6D4,
    'sky': 0xFF0EA5E9,
    'blue': 0xFF3B82F6,
    'cobalt': 0xFF2563EB,
    'navy': 0xFF1E3A8A,
    'indigo': 0xFF6366F1,
    'violet': 0xFF8B5CF6,
    'purple': 0xFFA855F7,
    'fuchsia': 0xFFD946EF,
    'pink': 0xFFEC4899,
    'rose': 0xFFF43F5E,
    'slate': 0xFF64748B,
    'gray': 0xFF6B7280,
    'grey': 0xFF6B7280,
    'zinc': 0xFF71717A,
    'neutral': 0xFF737373,
    'stone': 0xFF78716C,
  };

  /// Parses [yamlText] into a [WebChipYamlPlugin]. Always returns an instance:
  /// on syntax or validation problems, [WebChipYamlPlugin.parseError] carries
  /// an actionable message so Settings can highlight and fix it in place.
  static WebChipYamlPlugin parse(
    String yamlText, {
    String? filePath,
    String? fallbackId,
    String? inferredSuiteId,
  }) {
    final derivedId = _sanitizeId(
      fallbackId ??
          (filePath != null ? p.basenameWithoutExtension(filePath) : 'plugin'),
    );

    Object? doc;
    try {
      doc = loadYaml(yamlText);
    } on YamlException catch (error) {
      return WebChipYamlPlugin(
        id: derivedId,
        name: derivedId,
        suiteId: inferredSuiteId,
        match: const WebChipYamlMatchSpec(),
        rawYaml: yamlText,
        filePath: filePath,
        parseError: 'YAML syntax error: ${error.message}',
      );
    } catch (error) {
      return WebChipYamlPlugin(
        id: derivedId,
        name: derivedId,
        suiteId: inferredSuiteId,
        match: const WebChipYamlMatchSpec(),
        rawYaml: yamlText,
        filePath: filePath,
        parseError: 'Failed to parse YAML: $error',
      );
    }

    if (doc is! Map) {
      return WebChipYamlPlugin(
        id: derivedId,
        name: derivedId,
        suiteId: inferredSuiteId,
        match: const WebChipYamlMatchSpec(),
        rawYaml: yamlText,
        filePath: filePath,
        parseError: 'Top-level YAML document must be a key-value map.',
      );
    }

    final root = _toStringMap(doc);
    final rawId = _readString(root, const ['id', 'pluginId', 'plugin_id']);
    final id = _sanitizeId(
      (rawId != null && rawId.isNotEmpty) ? rawId : derivedId,
    );
    final name =
        _readString(root, const ['name', 'title', 'displayName', 'display_name']) ??
        id;
    final description = _readString(root, const ['description', 'summary']) ?? '';
    final author = _readString(root, const ['author']);
    final version = _readString(root, const ['version']);

    String? suiteId;
    String? suiteName = _readString(
      root,
      const ['suiteName', 'suite_name', 'packName', 'pack_name', 'groupName', 'group_name'],
    );
    final rawSuiteObj = root['suite'] ?? root['pack'] ?? root['group'];
    if (rawSuiteObj is Map) {
      final suiteMap = _toStringMap(rawSuiteObj);
      final rawSuiteId = _readString(suiteMap, const ['id', 'slug']);
      if (rawSuiteId != null && rawSuiteId.isNotEmpty) {
        suiteId = _sanitizeId(rawSuiteId);
      }
      suiteName ??= _readString(suiteMap, const ['name', 'title', 'label']);
    } else if (rawSuiteObj != null) {
      final s = rawSuiteObj.toString().trim();
      if (s.isNotEmpty) suiteId = _sanitizeId(s);
    }
    final explicitSuiteId = _readString(
      root,
      const ['suiteId', 'suite_id', 'packId', 'pack_id', 'groupId', 'group_id'],
    );
    if (explicitSuiteId != null && explicitSuiteId.isNotEmpty) {
      suiteId = _sanitizeId(explicitSuiteId);
    }
    suiteId ??= (inferredSuiteId != null && inferredSuiteId.trim().isNotEmpty)
        ? _sanitizeId(inferredSuiteId)
        : null;

    final enabled = _readBool(root, const ['enabled']) ?? true;
    final priority =
        (_readInt(root, const ['priority']) ?? 95).clamp(1, 100);
    final extendsPreset = _readString(
      root,
      const ['extends', 'extendsPreset', 'extends_preset', 'basePreset', 'base_preset'],
    );
    final replaceBuiltInButtons =
        _readBool(
          root,
          const [
            'replaceBuiltInButtons',
            'replace_built_in_buttons',
            'replaceButtons',
            'replace_buttons',
          ],
        ) ??
        false;

    final errors = <String>[];

    // Match rules (supports nested `match:` block OR top-level `domains:`/`hosts:`/`host:`)
    final matchNode = _readMap(root, const ['match', 'matcher', 'when']);
    final matchSpec = _parseMatchSpec(matchNode ?? root, errors);
    if (!matchSpec.hasMatcher) {
      errors.add(
        'Missing target website matcher: set `match.domains` (e.g. `[github.com]`) or `match.urlRegex`.',
      );
    }

    // Chip style
    final chipNode = _readMap(root, const ['chip', 'link', 'inline']);
    final chipStyle = chipNode != null
        ? _resolveChipStyleSvgs(
            _parseChipStyle(chipNode),
            filePath: filePath,
            errors: errors,
          )
        : const WebChipYamlChipStyle();

    // Card style
    final cardNode = _readMap(root, const ['card', 'panel', 'popup']);
    final cardStyle = cardNode != null
        ? _parseCardStyle(cardNode)
        : const WebChipYamlCardStyle();

    // Custom buttons (supports `buttons:` or `actions:` at root or inside `card:`)
    final rawButtons =
        root['buttons'] ??
        root['actions'] ??
        cardNode?['buttons'] ??
        cardNode?['actions'];
    final buttons = _parseButtons(rawButtons, id, errors);

    return WebChipYamlPlugin(
      id: id,
      name: name,
      description: description,
      author: author,
      version: version,
      suiteId: suiteId,
      suiteName: suiteName,
      enabled: enabled,
      priority: priority,
      extendsPreset: extendsPreset,
      match: matchSpec,
      chip: chipStyle,
      card: cardStyle,
      buttons: List<WebChipYamlButtonSpec>.unmodifiable(buttons),
      replaceBuiltInButtons: replaceBuiltInButtons,
      rawYaml: yamlText,
      filePath: filePath,
      parseError: errors.isEmpty ? null : errors.join(' '),
    );
  }

  /// Parses `#RGB`, `#RGBA`, `#RRGGBB`, `#AARRGGBB`, `0xAARRGGBB`,
  /// `rgb(r,g,b)`, `rgba(r,g,b,a)`, or a named color into an ARGB integer.
  static int? parseColorArgb(Object? raw) {
    if (raw == null) return null;
    if (raw is int) {
      if (raw >= 0 && raw <= 0xFFFFFF) return 0xFF000000 | raw;
      return raw & 0xFFFFFFFF;
    }
    final text = raw.toString().trim();
    if (text.isEmpty) return null;
    final lower = text.toLowerCase();

    final named = _namedColors[lower];
    if (named != null) return named;

    final palette = WebChipYamlPresets.paletteByName(lower);
    if (palette != null) return palette.pureArgb;

    if (lower.startsWith('0x')) {
      final hex = lower.substring(2);
      final parsed = int.tryParse(hex, radix: 16);
      if (parsed == null) return null;
      return hex.length <= 6 ? (0xFF000000 | parsed) : (parsed & 0xFFFFFFFF);
    }

    if (lower.startsWith('#')) {
      final hex = lower.substring(1);
      if (hex.length == 3) {
        final r = int.tryParse('${hex[0]}${hex[0]}', radix: 16);
        final g = int.tryParse('${hex[1]}${hex[1]}', radix: 16);
        final b = int.tryParse('${hex[2]}${hex[2]}', radix: 16);
        if (r == null || g == null || b == null) return null;
        return (0xFF << 24) | (r << 16) | (g << 8) | b;
      }
      if (hex.length == 4) {
        final a = int.tryParse('${hex[0]}${hex[0]}', radix: 16);
        final r = int.tryParse('${hex[1]}${hex[1]}', radix: 16);
        final g = int.tryParse('${hex[2]}${hex[2]}', radix: 16);
        final b = int.tryParse('${hex[3]}${hex[3]}', radix: 16);
        if (a == null || r == null || g == null || b == null) return null;
        return (a << 24) | (r << 16) | (g << 8) | b;
      }
      if (hex.length == 6) {
        final rgb = int.tryParse(hex, radix: 16);
        return rgb == null ? null : (0xFF000000 | rgb);
      }
      if (hex.length == 8) {
        final argb = int.tryParse(hex, radix: 16);
        return argb == null ? null : (argb & 0xFFFFFFFF);
      }
      return null;
    }

    final rgbMatch = RegExp(
      r'^rgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})(?:\s*,\s*([0-9.]+))?\s*\)$',
    ).firstMatch(lower);
    if (rgbMatch != null) {
      final r = (int.tryParse(rgbMatch.group(1)!) ?? 0).clamp(0, 255);
      final g = (int.tryParse(rgbMatch.group(2)!) ?? 0).clamp(0, 255);
      final b = (int.tryParse(rgbMatch.group(3)!) ?? 0).clamp(0, 255);
      final alphaRaw = rgbMatch.group(4);
      final a = alphaRaw == null
          ? 255
          : ((double.tryParse(alphaRaw) ?? 1.0) <= 1.0
                ? ((double.tryParse(alphaRaw) ?? 1.0) * 255).round()
                : (double.tryParse(alphaRaw) ?? 255).round())
              .clamp(0, 255);
      return (a << 24) | (r << 16) | (g << 8) | b;
    }

    return null;
  }

  /// Parses a gradient value supporting:
  /// - Named palette string (`"sunset"`, `"ocean"`, `"aurora"`, ...)
  /// - List of colors (`["#F97316", "#EC4899"]`)
  /// - Map `{ colors: [...], angle: 135 }` or `{ from: "#...", to: "#...", via: "#...", angle: 90 }`
  static WebChipYamlGradientSpec? parseGradient(Object? raw) {
    if (raw == null) return null;
    if (raw is String) {
      final palette = WebChipYamlPresets.paletteByName(raw);
      if (palette != null) {
        return WebChipYamlGradientSpec(
          colorArgbs: palette.gradientArgbs,
          angleDeg: palette.angleDeg,
        );
      }
      return null;
    }
    if (raw is List) {
      final colors = <int>[];
      for (final item in raw) {
        final parsed = parseColorArgb(item);
        if (parsed != null) colors.add(parsed);
      }
      if (colors.length >= 2) {
        return WebChipYamlGradientSpec(colorArgbs: List<int>.unmodifiable(colors));
      }
      return null;
    }
    if (raw is Map) {
      final map = _toStringMap(raw);
      final presetName = _readString(map, const ['preset', 'palette']);
      final angle = _readDouble(map, const ['angle', 'deg', 'degrees']);
      if (presetName != null) {
        final palette = WebChipYamlPresets.paletteByName(presetName);
        if (palette != null) {
          return WebChipYamlGradientSpec(
            colorArgbs: palette.gradientArgbs,
            angleDeg: angle ?? palette.angleDeg,
          );
        }
      }
      final colors = <int>[];
      final rawColors = map['colors'] ?? map['stops'];
      if (rawColors is List) {
        for (final item in rawColors) {
          final parsed = parseColorArgb(item);
          if (parsed != null) colors.add(parsed);
        }
      } else {
        final from = parseColorArgb(map['from'] ?? map['start']);
        final via = parseColorArgb(map['via'] ?? map['mid'] ?? map['middle']);
        final to = parseColorArgb(map['to'] ?? map['end']);
        if (from != null) colors.add(from);
        if (via != null) colors.add(via);
        if (to != null) colors.add(to);
      }
      if (colors.length >= 2) {
        return WebChipYamlGradientSpec(
          colorArgbs: List<int>.unmodifiable(colors),
          angleDeg: angle ?? 90,
        );
      }
    }
    return null;
  }

  static WebChipYamlMatchSpec _parseMatchSpec(
    Map<String, Object?> map,
    List<String> errors,
  ) {
    final domains = <String>[];
    final rawDomains =
        map['domains'] ?? map['hosts'] ?? map['domain'] ?? map['host'];
    if (rawDomains is String) {
      for (final part in rawDomains.split(RegExp(r'[\s,]+'))) {
        final norm = WebChipYamlMatchSpec.normalizeDomainPattern(part);
        if (norm.isNotEmpty) domains.add(norm);
      }
    } else if (rawDomains is List) {
      for (final item in rawDomains) {
        final norm = WebChipYamlMatchSpec.normalizeDomainPattern(
          item?.toString() ?? '',
        );
        if (norm.isNotEmpty) domains.add(norm);
      }
    }

    final schemes = <String>[];
    final rawSchemes = map['schemes'] ?? map['scheme'];
    if (rawSchemes is String) {
      final s = rawSchemes.trim().toLowerCase();
      if (s.isNotEmpty) schemes.add(s);
    } else if (rawSchemes is List) {
      for (final item in rawSchemes) {
        final s = item?.toString().trim().toLowerCase() ?? '';
        if (s.isNotEmpty) schemes.add(s);
      }
    }

    final pathPrefix = _readString(map, const ['pathPrefix', 'path_prefix']);
    final pathRegex = _readString(
      map,
      const ['pathRegex', 'path_regex', 'pathPattern', 'path_pattern'],
    );
    final fragmentRegex = _readString(
      map,
      const ['fragmentRegex', 'fragment_regex', 'hashRegex', 'hash_regex'],
    );
    final urlRegex = _readString(
      map,
      const ['urlRegex', 'url_regex', 'urlPattern', 'url_pattern'],
    );

    RegExp? compiledPath;
    if (pathRegex != null && pathRegex.isNotEmpty) {
      try {
        compiledPath = RegExp(pathRegex, caseSensitive: false);
      } on FormatException catch (e) {
        errors.add('Invalid match.pathRegex: ${e.message}.');
      }
    }

    RegExp? compiledFragment;
    if (fragmentRegex != null && fragmentRegex.isNotEmpty) {
      try {
        compiledFragment = RegExp(fragmentRegex, caseSensitive: false);
      } on FormatException catch (e) {
        errors.add('Invalid match.fragmentRegex: ${e.message}.');
      }
    }

    RegExp? compiledUrl;
    if (urlRegex != null && urlRegex.isNotEmpty) {
      try {
        compiledUrl = RegExp(urlRegex, caseSensitive: false);
      } on FormatException catch (e) {
        errors.add('Invalid match.urlRegex: ${e.message}.');
      }
    }

    return WebChipYamlMatchSpec(
      domains: List<String>.unmodifiable(domains),
      pathPrefix: pathPrefix,
      pathRegex: pathRegex,
      fragmentRegex: fragmentRegex,
      urlRegex: urlRegex,
      schemes: schemes.isEmpty
          ? const <String>['http', 'https']
          : List<String>.unmodifiable(schemes),
      compiledPathRegex: compiledPath,
      compiledFragmentRegex: compiledFragment,
      compiledUrlRegex: compiledUrl,
    );
  }

  /// Maximum accepted byte length for inline or file-backed custom SVG icons.
  static const int maxSvgBytes = 65536;

  /// Normalizes a YAML `chip.iconSvg` / `chip.iconFile` string into a safe,
  /// self-contained `<svg ...>...</svg>` document ready for `flutter_svg`.
  ///
  /// Accepts either a complete `<svg ...>...</svg>` document (stripping leading
  /// `<?xml ...?>`, `<!DOCTYPE ...>`, and comments) OR a concise inner vector
  /// snippet (`<path d="..."/>`, `<g>...</g>`, etc.), which is auto-wrapped in
  /// a `24×24` `currentColor` `<svg>` container. Rejects scripts and oversized
  /// payloads, returning `null` when invalid.
  static String? normalizeInlineSvg(String raw) {
    if (raw.length > maxSvgBytes) return null;
    var cleaned = raw.trim();
    if (cleaned.isEmpty) return null;

    // Strip XML prolog, DOCTYPE declarations, and comments (common in iconfont/Inkscape exports).
    cleaned = cleaned
        .replaceAll(RegExp(r'<\?xml[\s\S]*?\?>', caseSensitive: false), '')
        .replaceAll(RegExp(r'<!DOCTYPE[\s\S]*?>', caseSensitive: false), '')
        .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
        .trim();
    if (cleaned.isEmpty) return null;

    // Basic defense-in-depth against scriptable payloads.
    final dangerousRx = RegExp(
      r'<\s*script\b|javascript\s*:|<\s*foreignObject\b|\bon[a-z]+\s*=',
      caseSensitive: false,
    );
    if (dangerousRx.hasMatch(cleaned)) return null;

    if (RegExp(r'^<svg\b', caseSensitive: false).hasMatch(cleaned) &&
        RegExp(r'</svg\s*>$', caseSensitive: false).hasMatch(cleaned)) {
      return cleaned;
    }

    if (RegExp(
      r'^<(?:path|g|circle|rect|polygon|polyline|line|ellipse)\b',
      caseSensitive: false,
    ).hasMatch(cleaned)) {
      return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="currentColor">$cleaned</svg>';
    }

    return null;
  }

  static WebChipYamlChipStyle _resolveChipStyleSvgs(
    WebChipYamlChipStyle style, {
    required String? filePath,
    required List<String> errors,
  }) {
    String? resolvedSvg;
    if (style.iconSvg != null) {
      resolvedSvg = normalizeInlineSvg(style.iconSvg!);
      if (resolvedSvg == null) {
        errors.add(
          'Invalid `chip.iconSvg`: provide a valid `<svg>...</svg>` or `<path .../>` snippet (max 64 KB, no scripts).',
        );
      }
    } else if (style.iconFile != null) {
      if (filePath != null && filePath.isNotEmpty) {
        resolvedSvg = _loadRelativeSvgFile(
          relativeIconPath: style.iconFile!,
          yamlFilePath: filePath,
          errors: errors,
        );
      }
    }

    final resolvedLight = style.lightOverride != null
        ? _resolveChipStyleSvgs(
            style.lightOverride!,
            filePath: filePath,
            errors: errors,
          )
        : null;
    final resolvedDark = style.darkOverride != null
        ? _resolveChipStyleSvgs(
            style.darkOverride!,
            filePath: filePath,
            errors: errors,
          )
        : null;

    return WebChipYamlChipStyle(
      siteName: style.siteName,
      badge: style.badge,
      compactBadge: style.compactBadge,
      labelTemplate: style.labelTemplate,
      tooltip: style.tooltip,
      icon: style.icon,
      faviconHost: style.faviconHost,
      iconSvg: resolvedSvg,
      iconFile: style.iconFile,
      preserveIconColors: style.preserveIconColors,
      showIcon: style.showIcon,
      showBadge: style.showBadge,
      showArrow: style.showArrow,
      maxWidth: style.maxWidth,
      backgroundStyle: style.backgroundStyle,
      presetName: style.presetName,
      colorArgb: style.colorArgb,
      backgroundArgb: style.backgroundArgb,
      hoverBackgroundArgb: style.hoverBackgroundArgb,
      gradient: style.gradient,
      textArgb: style.textArgb,
      hoverTextArgb: style.hoverTextArgb,
      iconArgb: style.iconArgb,
      arrowArgb: style.arrowArgb,
      badgeBackgroundArgb: style.badgeBackgroundArgb,
      badgeTextArgb: style.badgeTextArgb,
      badgeRadius: style.badgeRadius,
      borderArgb: style.borderArgb,
      hoverBorderArgb: style.hoverBorderArgb,
      borderWidth: style.borderWidth,
      borderRadius: style.borderRadius,
      paddingX: style.paddingX,
      paddingY: style.paddingY,
      fontSize: style.fontSize,
      fontWeight: style.fontWeight,
      mono: style.mono,
      lightOverride: resolvedLight,
      darkOverride: resolvedDark,
    );
  }

  static String? _loadRelativeSvgFile({
    required String relativeIconPath,
    required String yamlFilePath,
    required List<String> errors,
  }) {
    final trimmed = relativeIconPath.trim();
    if (trimmed.isEmpty) return null;
    if (p.isAbsolute(trimmed)) {
      errors.add(
        '`chip.iconFile` must be a relative path inside the plugin directory (got "$trimmed").',
      );
      return null;
    }
    if (p.extension(trimmed).toLowerCase() != '.svg') {
      errors.add('`chip.iconFile` must point to a `.svg` file (got "$trimmed").');
      return null;
    }
    final baseDir = p.normalize(p.dirname(yamlFilePath));
    final resolvedPath = p.normalize(p.join(baseDir, trimmed));
    if (!p.isWithin(baseDir, resolvedPath)) {
      errors.add(
        '`chip.iconFile` cannot escape the plugin directory (got "$trimmed").',
      );
      return null;
    }
    try {
      final file = File(resolvedPath);
      if (!file.existsSync()) {
        errors.add('`chip.iconFile` not found: "$trimmed".');
        return null;
      }
      final length = file.lengthSync();
      if (length > maxSvgBytes) {
        errors.add('`chip.iconFile` exceeds 64 KB limit: "$trimmed".');
        return null;
      }
      final raw = file.readAsStringSync();
      final normalized = normalizeInlineSvg(raw);
      if (normalized == null) {
        errors.add('`chip.iconFile` does not contain valid SVG markup: "$trimmed".');
      }
      return normalized;
    } catch (error) {
      errors.add('Could not read `chip.iconFile` "$trimmed": $error');
      return null;
    }
  }

  static WebChipYamlChipStyle _parseChipStyle(Map<String, Object?> map) {
    final lightMap = _readMap(map, const ['light']);
    final darkMap = _readMap(map, const ['dark']);

    final rawGradient = map['gradient'] ?? map['backgroundGradient'] ?? map['background_gradient'];
    final gradientAngle = _readDouble(map, const ['gradientAngle', 'gradient_angle']);
    var gradient = parseGradient(rawGradient);
    if (gradient != null && gradientAngle != null) {
      gradient = WebChipYamlGradientSpec(
        colorArgbs: gradient.colorArgbs,
        angleDeg: gradientAngle,
      );
    }

    final presetName = _readString(map, const ['preset', 'palette', 'colorPreset', 'color_preset']);
    final explicitStyle = _parseColorStyle(
      _readString(map, const ['style', 'backgroundStyle', 'background_style', 'fill']),
    );

    return WebChipYamlChipStyle(
      siteName: _readString(map, const ['siteName', 'site_name', 'site']),
      badge: _readNullableStringKeepEmpty(map, const ['badge', 'kindBadge', 'kind_badge']),
      compactBadge: _readString(map, const ['compactBadge', 'compact_badge']),
      labelTemplate: _readString(map, const ['labelTemplate', 'label_template', 'template']),
      tooltip: _readString(map, const ['tooltip', 'tooltipSubtitle', 'tooltip_subtitle']),
      icon: _readString(map, const ['icon', 'brandIcon', 'brand_icon', 'brandIconId']),
      faviconHost: _readString(map, const ['faviconHost', 'favicon_host', 'faviconDomain', 'favicon_domain']),
      iconSvg: _readString(map, const ['iconSvg', 'icon_svg', 'svg', 'svgIcon', 'svg_icon']),
      iconFile: _readString(map, const ['iconFile', 'icon_file', 'svgFile', 'svg_file']),
      preserveIconColors: _readBool(
        map,
        const [
          'preserveIconColors',
          'preserve_icon_colors',
          'iconPreserveColors',
          'icon_preserve_colors',
          'multicolorIcon',
          'multicolor_icon',
        ],
      ),
      showIcon: _readBool(map, const ['showIcon', 'show_icon']),
      showBadge: _readBool(map, const ['showBadge', 'show_badge']),
      showArrow: _readBool(map, const ['showArrow', 'show_arrow']),
      maxWidth: _readDouble(map, const ['maxWidth', 'max_width'])?.clamp(80.0, 640.0),
      backgroundStyle: explicitStyle ?? (gradient != null ? WebChipColorStyle.gradient : null),
      presetName: presetName,
      colorArgb: parseColorArgb(map['color'] ?? map['accent'] ?? map['accentColor'] ?? map['accent_color']),
      backgroundArgb: parseColorArgb(map['background'] ?? map['backgroundColor'] ?? map['background_color'] ?? map['bg']),
      hoverBackgroundArgb: parseColorArgb(map['hoverBackground'] ?? map['hover_background'] ?? map['hoverBg'] ?? map['hover_bg']),
      gradient: gradient,
      textArgb: parseColorArgb(map['textColor'] ?? map['text_color'] ?? map['fg'] ?? map['foreground']),
      hoverTextArgb: parseColorArgb(map['hoverTextColor'] ?? map['hover_text_color'] ?? map['hoverFg']),
      iconArgb: parseColorArgb(map['iconColor'] ?? map['icon_color']),
      arrowArgb: parseColorArgb(map['arrowColor'] ?? map['arrow_color']),
      badgeBackgroundArgb: parseColorArgb(map['badgeBackground'] ?? map['badge_background'] ?? map['badgeBg']),
      badgeTextArgb: parseColorArgb(map['badgeTextColor'] ?? map['badge_text_color'] ?? map['badgeText'] ?? map['badgeFg']),
      badgeRadius: _readDouble(map, const ['badgeRadius', 'badge_radius'])?.clamp(0.0, 24.0),
      borderArgb: parseColorArgb(map['borderColor'] ?? map['border_color'] ?? map['border']),
      hoverBorderArgb: parseColorArgb(map['hoverBorderColor'] ?? map['hover_border_color']),
      borderWidth: _readDouble(map, const ['borderWidth', 'border_width'])?.clamp(0.0, 6.0),
      borderRadius: _readDouble(map, const ['borderRadius', 'border_radius', 'radius'])?.clamp(0.0, 999.0),
      paddingX: _readDouble(map, const ['paddingX', 'padding_x', 'horizontalPadding'])?.clamp(0.0, 32.0),
      paddingY: _readDouble(map, const ['paddingY', 'padding_y', 'verticalPadding'])?.clamp(0.0, 16.0),
      fontSize: _readDouble(map, const ['fontSize', 'font_size'])?.clamp(8.0, 20.0),
      fontWeight: _parseFontWeight(_readString(map, const ['fontWeight', 'font_weight'])),
      mono: _readBool(map, const ['mono', 'monospace']),
      lightOverride: lightMap != null ? _parseChipStyle(lightMap) : null,
      darkOverride: darkMap != null ? _parseChipStyle(darkMap) : null,
    );
  }

  static WebChipYamlCardStyle _parseCardStyle(Map<String, Object?> map) {
    final lightMap = _readMap(map, const ['light']);
    final darkMap = _readMap(map, const ['dark']);

    final rawAccentColors = map['accentColors'] ?? map['accent_colors'];
    List<int>? accentArgbs;
    if (rawAccentColors is String) {
      final pal = WebChipYamlPresets.paletteByName(rawAccentColors);
      if (pal != null) {
        accentArgbs = pal.gradientArgbs;
      } else {
        final single = parseColorArgb(rawAccentColors);
        if (single != null) accentArgbs = <int>[single];
      }
    } else if (rawAccentColors is List) {
      final parsed = <int>[];
      for (final item in rawAccentColors) {
        final c = parseColorArgb(item);
        if (c != null) parsed.add(c);
      }
      if (parsed.isNotEmpty) accentArgbs = List<int>.unmodifiable(parsed);
    }

    return WebChipYamlCardStyle(
      backgroundStyle: _parseColorStyle(
        _readString(map, const ['style', 'backgroundStyle', 'background_style']),
      ),
      presetName: _readString(map, const ['preset', 'palette', 'colorPreset', 'color_preset']),
      colorArgb: parseColorArgb(map['color'] ?? map['accent'] ?? map['accentColor'] ?? map['accent_color']),
      surfaceArgb: parseColorArgb(map['surface'] ?? map['background'] ?? map['backgroundColor'] ?? map['background_color']),
      surfaceGradient: parseGradient(map['surfaceGradient'] ?? map['surface_gradient'] ?? map['gradient']),
      headerBackgroundArgb: parseColorArgb(map['headerBackground'] ?? map['header_background'] ?? map['headerBg']),
      headerGradient: parseGradient(map['headerGradient'] ?? map['header_gradient']),
      headerTextArgb: parseColorArgb(map['headerText'] ?? map['header_text'] ?? map['headerTextColor']),
      headerMutedArgb: parseColorArgb(map['headerMuted'] ?? map['header_muted']),
      headerIconArgb: parseColorArgb(map['headerIconColor'] ?? map['header_icon_color']),
      footerBackgroundArgb: parseColorArgb(map['footerBackground'] ?? map['footer_background'] ?? map['footerBg']),
      borderArgb: parseColorArgb(map['borderColor'] ?? map['border_color'] ?? map['border']),
      borderWidth: _readDouble(map, const ['borderWidth', 'border_width'])?.clamp(0.0, 6.0),
      dividerArgb: parseColorArgb(map['dividerColor'] ?? map['divider_color'] ?? map['divider']),
      borderRadius: _readDouble(map, const ['borderRadius', 'border_radius', 'radius'])?.clamp(0.0, 32.0),
      paddingX: _readDouble(map, const ['paddingX', 'padding_x'])?.clamp(4.0, 32.0),
      paddingY: _readDouble(map, const ['paddingY', 'padding_y'])?.clamp(4.0, 28.0),
      accentShape: _parseAccentShape(_readString(map, const ['accentShape', 'accent_shape'])),
      accentArgbs: accentArgbs,
      accentThickness: _readDouble(map, const ['accentThickness', 'accent_thickness'])?.clamp(1.0, 10.0),
      titleArgb: parseColorArgb(map['titleColor'] ?? map['title_color'] ?? map['bodyTitle']),
      subtitleArgb: parseColorArgb(map['subtitleColor'] ?? map['subtitle_color'] ?? map['bodySubtitle']),
      bodyArgb: parseColorArgb(map['bodyColor'] ?? map['body_color'] ?? map['bodyText']),
      mutedArgb: parseColorArgb(map['mutedColor'] ?? map['muted_color'] ?? map['bodyMuted']),
      serifTitle: _readBool(map, const ['serifTitle', 'serif_title']),
      monoTitle: _readBool(map, const ['monoTitle', 'mono_title']),
      titleBottomRule: _readBool(map, const ['titleBottomRule', 'title_bottom_rule']),
      uppercaseStatus: _readBool(map, const ['uppercaseStatus', 'uppercase_status']),
      solidStatusPill: _readBool(map, const ['solidStatusPill', 'solid_status_pill']),
      metricsLayout: _parseMetricsLayout(_readString(map, const ['metricsLayout', 'metrics_layout'])),
      badgeBackgroundArgb: parseColorArgb(map['badgeBackground'] ?? map['badge_background']),
      badgeTextArgb: parseColorArgb(map['badgeText'] ?? map['badge_text'] ?? map['badgeTextColor']),
      metricBackgroundArgb: parseColorArgb(map['metricBackground'] ?? map['metric_background']),
      metricBorderArgb: parseColorArgb(map['metricBorder'] ?? map['metric_border']),
      metricValueArgb: parseColorArgb(map['metricValueColor'] ?? map['metric_value_color']),
      metricLabelArgb: parseColorArgb(map['metricLabelColor'] ?? map['metric_label_color']),
      statusOkArgb: parseColorArgb(map['statusOkColor'] ?? map['status_ok_color']),
      statusWarnArgb: parseColorArgb(map['statusWarnColor'] ?? map['status_warn_color']),
      statusDangerArgb: parseColorArgb(map['statusDangerColor'] ?? map['status_danger_color']),
      statusInfoArgb: parseColorArgb(map['statusInfoColor'] ?? map['status_info_color']),
      statusNeutralArgb: parseColorArgb(map['statusNeutralColor'] ?? map['status_neutral_color']),
      buttonStyle: _parseButtonStyle(_readString(map, const ['buttonStyle', 'button_style'])),
      buttonRadius: _readDouble(map, const ['buttonRadius', 'button_radius'])?.clamp(0.0, 999.0),
      buttonBorderWidth: _readDouble(map, const ['buttonBorderWidth', 'button_border_width'])?.clamp(0.0, 4.0),
      buttonPaddingX: _readDouble(map, const ['buttonPaddingX', 'button_padding_x'])?.clamp(4.0, 24.0),
      buttonPaddingY: _readDouble(map, const ['buttonPaddingY', 'button_padding_y'])?.clamp(2.0, 14.0),
      primaryButtonBackgroundArgb: parseColorArgb(map['primaryButtonBackground'] ?? map['primary_button_background'] ?? map['primaryBg']),
      primaryButtonGradient: parseGradient(map['primaryButtonGradient'] ?? map['primary_button_gradient']),
      primaryButtonTextArgb: parseColorArgb(map['primaryButtonText'] ?? map['primary_button_text'] ?? map['primaryFg']),
      primaryButtonBorderArgb: parseColorArgb(map['primaryButtonBorder'] ?? map['primary_button_border']),
      secondaryButtonBackgroundArgb: parseColorArgb(map['secondaryButtonBackground'] ?? map['secondary_button_background'] ?? map['secondaryBg']),
      secondaryButtonTextArgb: parseColorArgb(map['secondaryButtonText'] ?? map['secondary_button_text'] ?? map['secondaryFg']),
      secondaryButtonBorderArgb: parseColorArgb(map['secondaryButtonBorder'] ?? map['secondary_button_border'] ?? map['secondaryBorder']),
      hideOpenButton: _readBool(map, const ['hideOpenButton', 'hide_open_button']),
      openButtonLabel: _readString(map, const ['openButtonLabel', 'open_button_label']),
      openButtonIcon: _parseActionIcon(_readString(map, const ['openButtonIcon', 'open_button_icon'])),
      lightOverride: lightMap != null ? _parseCardStyle(lightMap) : null,
      darkOverride: darkMap != null ? _parseCardStyle(darkMap) : null,
    );
  }

  static List<WebChipYamlButtonSpec> _parseButtons(
    Object? raw,
    String pluginId,
    List<String> errors,
  ) {
    if (raw == null) return const <WebChipYamlButtonSpec>[];
    if (raw is! List) {
      errors.add('`buttons` must be a YAML list of button definitions.');
      return const <WebChipYamlButtonSpec>[];
    }
    final out = <WebChipYamlButtonSpec>[];
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      if (item is! Map) continue;
      final map = _toStringMap(item);
      final label = _readString(map, const ['label', 'text', 'title']);
      if (label == null || label.isEmpty) {
        errors.add('Button #${i + 1} is missing a `label`.');
        continue;
      }
      final rawKind = _readString(map, const ['action', 'kind', 'type']);
      final urlPayload = _readString(map, const ['url', 'href']);
      final copyPayload = _readString(map, const ['copy', 'copyText', 'copy_text']);
      final promptPayload = _readString(map, const ['prompt', 'ask']);
      final genericPayload = _readString(map, const ['payload', 'value', 'text']);

      final WebChipActionKind kind;
      final String payload;
      switch (rawKind?.toLowerCase()) {
        case 'openurl':
        case 'open_url':
        case 'open':
        case 'url':
        case 'link':
          kind = WebChipActionKind.openUrl;
          payload = urlPayload ?? genericPayload ?? '{url}';
        case 'copytext':
        case 'copy_text':
        case 'copy':
          kind = WebChipActionKind.copyText;
          payload = copyPayload ?? genericPayload ?? '{url}';
        case 'askagent':
        case 'ask_agent':
        case 'ask':
        case 'prompt':
        case 'agent':
          kind = WebChipActionKind.askAgent;
          payload = promptPayload ?? genericPayload ?? 'Analyze {url}';
        default:
          if (promptPayload != null) {
            kind = WebChipActionKind.askAgent;
            payload = promptPayload;
          } else if (copyPayload != null) {
            kind = WebChipActionKind.copyText;
            payload = copyPayload;
          } else {
            kind = WebChipActionKind.openUrl;
            payload = urlPayload ?? genericPayload ?? '{url}';
          }
      }

      final icon =
          _parseActionIcon(_readString(map, const ['icon'])) ??
          switch (kind) {
            WebChipActionKind.openUrl => WebChipActionIcon.open,
            WebChipActionKind.copyText => WebChipActionIcon.copy,
            WebChipActionKind.askAgent => WebChipActionIcon.sparkle,
          };

      final buttonId = _sanitizeId(
        _readString(map, const ['id']) ?? '${pluginId}_btn_${i + 1}',
      );
      final gradient = parseGradient(map['gradient']);
      final explicitStyle = _parseButtonStyle(
        _readString(map, const ['style', 'variant']),
      );

      out.add(
        WebChipYamlButtonSpec(
          id: buttonId,
          label: label,
          tooltip: _readString(map, const ['tooltip', 'hint']),
          kind: kind,
          icon: icon,
          payloadTemplate: payload,
          style: explicitStyle ??
              (gradient != null ? WebChipButtonVisualStyle.gradient : null),
          backgroundArgb: parseColorArgb(
            map['background'] ?? map['backgroundColor'] ?? map['background_color'] ?? map['bg'] ?? map['color'],
          ),
          gradient: gradient,
          textArgb: parseColorArgb(
            map['textColor'] ?? map['text_color'] ?? map['fg'] ?? map['foreground'],
          ),
          borderArgb: parseColorArgb(
            map['borderColor'] ?? map['border_color'] ?? map['border'],
          ),
          borderWidth: _readDouble(map, const ['borderWidth', 'border_width'])
              ?.clamp(0.0, 4.0),
          borderRadius:
              _readDouble(map, const ['borderRadius', 'border_radius', 'radius'])
                  ?.clamp(0.0, 999.0),
        ),
      );
    }
    return out;
  }

  static WebChipColorStyle? _parseColorStyle(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'pure' || 'solid' || 'filled' => WebChipColorStyle.pure,
        'gradient' || 'linear' || 'linear-gradient' => WebChipColorStyle.gradient,
        'tinted' || 'tint' || 'soft' || 'subtle' => WebChipColorStyle.tinted,
        'outlined' || 'outline' || 'border' => WebChipColorStyle.outlined,
        _ => null,
      };

  static WebChipButtonVisualStyle? _parseButtonStyle(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'primary' => WebChipButtonVisualStyle.primary,
        'secondary' => WebChipButtonVisualStyle.secondary,
        'filled' || 'solid' || 'pure' => WebChipButtonVisualStyle.filled,
        'tonal' || 'tinted' || 'soft' => WebChipButtonVisualStyle.tonal,
        'outlined' || 'outline' => WebChipButtonVisualStyle.outlined,
        'ghost' || 'text' || 'quiet' => WebChipButtonVisualStyle.ghost,
        'gradient' => WebChipButtonVisualStyle.gradient,
        _ => null,
      };

  static WebChipYamlFontWeight? _parseFontWeight(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'normal' || 'regular' || '400' => WebChipYamlFontWeight.normal,
        'medium' || '500' => WebChipYamlFontWeight.medium,
        'semibold' || 'semi-bold' || '600' => WebChipYamlFontWeight.semibold,
        'bold' || '700' => WebChipYamlFontWeight.bold,
        _ => null,
      };

  static WebChipYamlAccentShape? _parseAccentShape(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'none' => WebChipYamlAccentShape.none,
        'topbar' || 'top_bar' || 'top' => WebChipYamlAccentShape.topBar,
        'leftrail' || 'left_rail' || 'left' => WebChipYamlAccentShape.leftRail,
        _ => null,
      };

  static WebChipYamlMetricsLayout? _parseMetricsLayout(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'pills' || 'pill' => WebChipYamlMetricsLayout.pills,
        'githubdiffbar' || 'github_diff_bar' || 'diff' =>
          WebChipYamlMetricsLayout.githubDiffBar,
        'gitlabpipelinebar' || 'gitlab_pipeline_bar' || 'pipeline' =>
          WebChipYamlMetricsLayout.gitlabPipelineBar,
        'packagescoreboard' || 'package_scoreboard' || 'scoreboard' =>
          WebChipYamlMetricsLayout.packageScoreboard,
        'editorialstrip' || 'editorial_strip' || 'editorial' =>
          WebChipYamlMetricsLayout.editorialStrip,
        _ => null,
      };

  static WebChipActionIcon? _parseActionIcon(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'open' || 'browser' || 'web' => WebChipActionIcon.open,
        'diff' || 'files' => WebChipActionIcon.diff,
        'checks' || 'check' => WebChipActionIcon.checks,
        'pipelines' || 'pipeline' => WebChipActionIcon.pipelines,
        'repo' || 'folder' => WebChipActionIcon.repo,
        'issues' || 'issue' => WebChipActionIcon.issues,
        'docs' || 'doc' || 'document' => WebChipActionIcon.docs,
        'pdf' => WebChipActionIcon.pdf,
        'copy' || 'clipboard' => WebChipActionIcon.copy,
        'terminal' || 'cmd' || 'shell' => WebChipActionIcon.terminal,
        'branch' || 'git' => WebChipActionIcon.branch,
        'play' || 'run' => WebChipActionIcon.play,
        'sparkle' || 'ai' || 'agent' || 'magic' => WebChipActionIcon.sparkle,
        'link' || 'url' => WebChipActionIcon.link,
        'code' => WebChipActionIcon.code,
        'star' => WebChipActionIcon.star,
        'bolt' || 'flash' || 'zap' => WebChipActionIcon.bolt,
        _ => null,
      };

  static Map<String, Object?> _toStringMap(Map<dynamic, dynamic> raw) {
    final result = <String, Object?>{};
    for (final entry in raw.entries) {
      result[entry.key.toString()] = entry.value;
    }
    return result;
  }

  static Map<String, Object?>? _readMap(
    Map<String, Object?> map,
    List<String> keys,
  ) {
    for (final key in keys) {
      final value = map[key];
      if (value is Map) return _toStringMap(value);
    }
    return null;
  }

  static String? _readString(Map<String, Object?> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value == null) continue;
      final str = value.toString().trim();
      if (str.isNotEmpty) return str;
    }
    return null;
  }

  static String? _readNullableStringKeepEmpty(
    Map<String, Object?> map,
    List<String> keys,
  ) {
    for (final key in keys) {
      if (!map.containsKey(key)) continue;
      final value = map[key];
      if (value == null) return null;
      return value.toString().trim();
    }
    return null;
  }

  static bool? _readBool(Map<String, Object?> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value is bool) return value;
      if (value is String) {
        final lower = value.trim().toLowerCase();
        if (lower == 'true' || lower == 'yes' || lower == 'on') return true;
        if (lower == 'false' || lower == 'no' || lower == 'off') return false;
      }
    }
    return null;
  }

  static int? _readInt(Map<String, Object?> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value is int) return value;
      if (value is num) return value.round();
      if (value is String) {
        final parsed = int.tryParse(value.trim());
        if (parsed != null) return parsed;
      }
    }
    return null;
  }

  static double? _readDouble(Map<String, Object?> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value is num) return value.toDouble();
      if (value is String) {
        final parsed = double.tryParse(
          value.trim().replaceAll(RegExp(r'px$|deg$', caseSensitive: false), ''),
        );
        if (parsed != null) return parsed;
      }
    }
    return null;
  }

  static String _sanitizeId(String raw) {
    final cleaned = raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return cleaned.isEmpty ? 'yaml-plugin' : cleaned;
  }

  /// Picks readable white or near-black foreground ARGB against [bgArgb].
  static int readableForegroundFor(int bgArgb) {
    final whiteContrast = WebChipCssExtractor.contrastRatio(0xFFFFFFFF, bgArgb);
    final darkContrast = WebChipCssExtractor.contrastRatio(0xFF111827, bgArgb);
    return whiteContrast >= darkContrast ? 0xFFFFFFFF : 0xFF111827;
  }

  /// Toggles or inserts the top-level `enabled:` key inside [yamlSource] while
  /// preserving comments and surrounding user formatting.
  static String rewriteEnabledFlag(String yamlSource, bool enabled) {
    final rx = RegExp(
      r'^(enabled\s*:\s*)([^\r\n#]*?)([ \t]*(?:#[^\r\n]*)?)$',
      multiLine: true,
    );
    if (rx.hasMatch(yamlSource)) {
      return yamlSource.replaceFirstMapped(
        rx,
        (m) => '${m.group(1)}$enabled${m.group(3)}',
      );
    }
    final lineBreak = yamlSource.contains('\r\n') ? '\r\n' : '\n';
    final nameRx = RegExp(r'^(?:name|id)\s*:[^\r\n]*', multiLine: true);
    final match = nameRx.firstMatch(yamlSource);
    if (match != null) {
      final insertPos = match.end;
      return '${yamlSource.substring(0, insertPos)}${lineBreak}enabled: $enabled${yamlSource.substring(insertPos)}';
    }
    return 'enabled: $enabled$lineBreak$yamlSource';
  }
}

/// O(1) domain & wildcard suffix lookup index allowing Polyglot's YAML Web Chip
/// registries to scale cleanly to hundreds or thousands of plugins without
/// linear per-URL scans.
final class WebChipYamlHostIndex<T> {
  WebChipYamlHostIndex._({
    required this._exactHost,
    required this._wildcardSuffix,
    required this._globalWildcards,
    required this._comparator,
  });

  factory WebChipYamlHostIndex.empty() => WebChipYamlHostIndex<T>._(
    exactHost: const {},
    wildcardSuffix: const {},
    globalWildcards: const [],
    comparator: (_, _) => 0,
  );

  factory WebChipYamlHostIndex.build(
    Iterable<T> items, {
    required List<String> Function(T item) domainsOf,
    required int Function(T item) priorityOf,
    required String Function(T item) idOf,
  }) {
    int cmp(T a, T b) {
      final byPrio = priorityOf(b).compareTo(priorityOf(a));
      return byPrio != 0 ? byPrio : idOf(a).compareTo(idOf(b));
    }

    final exactHost = <String, List<T>>{};
    final wildcardSuffix = <String, List<T>>{};
    final globalWildcards = <T>[];

    for (final item in items) {
      final domains = domainsOf(item);
      if (domains.isEmpty) {
        globalWildcards.add(item);
        continue;
      }
      var addedGlobal = false;
      for (final raw in domains) {
        final norm = WebChipYamlMatchSpec.normalizeDomainPattern(raw);
        if (norm.isEmpty) continue;
        if (norm == '*') {
          if (!addedGlobal) {
            globalWildcards.add(item);
            addedGlobal = true;
          }
        } else if (norm.startsWith('*.')) {
          final suffix = norm.substring(2);
          if (suffix.isNotEmpty) {
            (wildcardSuffix[suffix] ??= <T>[]).add(item);
          }
        } else {
          (exactHost[norm] ??= <T>[]).add(item);
        }
      }
    }

    for (final list in exactHost.values) {
      list.sort(cmp);
    }
    for (final list in wildcardSuffix.values) {
      list.sort(cmp);
    }
    globalWildcards.sort(cmp);

    return WebChipYamlHostIndex<T>._(
      exactHost: exactHost,
      wildcardSuffix: wildcardSuffix,
      globalWildcards: List<T>.unmodifiable(globalWildcards),
      comparator: cmp,
    );
  }

  final Map<String, List<T>> _exactHost;
  final Map<String, List<T>> _wildcardSuffix;
  final List<T> _globalWildcards;
  final int Function(T a, T b) _comparator;

  bool get isEmpty =>
      _exactHost.isEmpty &&
      _wildcardSuffix.isEmpty &&
      _globalWildcards.isEmpty;

  /// Returns priority-sorted candidates that could match [rawHost] in O(1)
  /// expected time (at most 1 exact lookup + ~2–4 dot-suffix lookups).
  List<T> candidatesForHost(String rawHost) {
    if (isEmpty) return const [];
    final host = WebChipYamlMatchSpec.normalizeDomainPattern(rawHost);
    if (host.isEmpty) return _globalWildcards;

    final exact = _exactHost[host];
    List<T>? singleBucket = exact;
    List<T>? merged;

    void addBucket(List<T>? bucket) {
      if (bucket == null || bucket.isEmpty) return;
      if (merged != null) {
        for (final item in bucket) {
          if (!merged!.contains(item)) merged!.add(item);
        }
        return;
      }
      if (singleBucket == null) {
        singleBucket = bucket;
      } else {
        merged = <T>[...singleBucket!];
        for (final item in bucket) {
          if (!merged!.contains(item)) merged!.add(item);
        }
      }
    }

    // Check `*.host` itself (e.g. `*.aliyun.com` matches `aliyun.com`) and all
    // parent domain suffixes (`console.aliyun.com`, `aliyun.com`).
    addBucket(_wildcardSuffix[host]);
    var dot = host.indexOf('.');
    while (dot >= 0 && dot + 1 < host.length) {
      final suffix = host.substring(dot + 1);
      addBucket(_wildcardSuffix[suffix]);
      dot = host.indexOf('.', dot + 1);
    }

    addBucket(_globalWildcards);

    if (merged != null) {
      merged!.sort(_comparator);
      return merged!;
    }
    return singleBucket ?? const [];
  }
}

/// Logical batch suite grouping multiple related [WebChipYamlPlugin]s (e.g.
/// `Alibaba Cloud (Aliyun)` containing SLS, ARMS, RocketMQ, PolarDB, Docs).
@immutable
final class WebChipYamlSuiteGroup {
  const WebChipYamlSuiteGroup({
    required this.id,
    required this.name,
    required this.plugins,
  });

  final String id;
  final String name;
  final List<WebChipYamlPlugin> plugins;

  int get totalCount => plugins.length;
  int get activeCount => plugins.where((p) => p.isActive).length;
  int get enabledCount => plugins.where((p) => p.enabled).length;
  bool get allEnabled => plugins.isNotEmpty && enabledCount == plugins.length;
  bool get anyEnabled => enabledCount > 0;
  bool get hasErrors => plugins.any((p) => p.parseError != null);

  /// Up to 4 distinct representative swatch colors sampled across the suite.
  List<int> get swatchArgbs {
    final out = <int>[];
    for (final plugin in plugins) {
      for (final argb in plugin.previewSwatchArgbs) {
        if (!out.contains(argb)) {
          out.add(argb);
          if (out.length >= 4) return out;
        }
      }
    }
    return out.isEmpty ? const <int>[0xFF6366F1] : out;
  }

  /// Representative plugin providing a custom SVG emblem for the suite header
  /// (prefers a root/console plugin matching the suite ID when present).
  WebChipYamlPlugin? get representativeIconPlugin {
    WebChipYamlPlugin? fallback;
    for (final plugin in plugins) {
      final svg = plugin.chip.iconSvg;
      if (svg == null || svg.isEmpty) continue;
      if (plugin.id == id ||
          plugin.id == '$id-console' ||
          plugin.id == '$id-home') {
        return plugin;
      }
      fallback ??= plugin;
    }
    return fallback;
  }

  /// Representative plugin for the suite header preview (prefers a plugin with
  /// a custom SVG, then a root/console plugin matching the suite ID, then the
  /// first plugin so live website favicons can be fetched automatically).
  WebChipYamlPlugin? get representativePreviewPlugin {
    final svgRep = representativeIconPlugin;
    if (svgRep != null) return svgRep;
    for (final plugin in plugins) {
      if (plugin.id == id ||
          plugin.id == '$id-console' ||
          plugin.id == '$id-home') {
        return plugin;
      }
    }
    return plugins.isEmpty ? null : plugins.first;
  }
}

/// Adapts a [WebChipYamlPlugin]'s `buttons:` section into a prioritized
/// [WebChipSiteActionProvider] for [WebChipSiteActionsRegistry].
final class WebChipYamlSiteActionProvider extends WebChipSiteActionProvider {
  const WebChipYamlSiteActionProvider(this.plugin);

  final WebChipYamlPlugin plugin;

  @override
  String get id => plugin.registryId;

  @override
  int get priority => plugin.priority;

  @override
  bool get mergeWithFallbackActions => !plugin.replaceBuiltInButtons;

  @override
  List<String> get indexedDomains => plugin.match.domains;

  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (!plugin.isActive || plugin.buttons.isEmpty) return null;
    final matched = plugin.match.matchUri(uri);
    if (matched == null) return null;
    return plugin.buttons
        .map(
          (b) => b.instantiate(
            uri,
            title: title,
            siteName: plugin.chip.siteName ?? plugin.name,
            pathMatch: matched.pathMatch,
            fragmentMatch: matched.fragmentMatch,
            urlMatch: matched.urlMatch,
          ),
        )
        .toList(growable: false);
  }
}

/// Hot-swaps all YAML action providers inside [registry] without touching
/// built-in providers.
void syncYamlPluginsToActionsRegistry(
  WebChipSiteActionsRegistry registry,
  List<WebChipYamlPlugin> plugins,
) {
  final yamlProviders = <WebChipSiteActionProvider>[
    for (final plugin in plugins)
      if (plugin.isActive && plugin.buttons.isNotEmpty)
        WebChipYamlSiteActionProvider(plugin),
  ];
  registry.syncYamlActionProviders(yamlProviders);
}

final class _CachedPluginFile {
  const _CachedPluginFile({
    required this.modified,
    required this.size,
    required this.plugin,
  });

  final DateTime modified;
  final int size;
  final WebChipYamlPlugin plugin;
}

/// Manages hot-swappable YAML Web Chip plugins stored as `*.yaml` / `*.yml`
/// files inside [pluginsDirPath] (including nested suite subdirectories like
/// `aliyun/*.yaml`).
///
/// Supports instant single-plugin & batch suite operations (create, edit,
/// enable/disable single or suite, import files or entire suite folders, delete
/// single or suite), incremental `(mtime, size)` stat caching for fast scaling
/// to 500+ plugins, and recursive live filesystem watching.
final class WebChipYamlPluginManager extends ChangeNotifier {
  WebChipYamlPluginManager({
    required this.pluginsDirPath,
    this.debounceDuration = const Duration(milliseconds: 180),
  });

  final String pluginsDirPath;
  final Duration debounceDuration;

  static const int _maxScanDepth = 3;
  static const Set<String> _ignoredDirNames = <String>{
    '.git',
    '.github',
    'node_modules',
    '.dart_tool',
  };

  List<WebChipYamlPlugin> _plugins = const <WebChipYamlPlugin>[];
  final Map<String, _CachedPluginFile> _fileCache = <String, _CachedPluginFile>{};
  StreamSubscription<FileSystemEvent>? _watchSub;
  Timer? _debounceTimer;
  bool _disposed = false;
  bool _loading = false;
  int _lastParsedFileCount = 0;
  int _lastCacheHitCount = 0;

  List<WebChipYamlPlugin> get plugins => _plugins;

  List<WebChipYamlPlugin> get activePlugins =>
      _plugins.where((p) => p.isActive).toList(growable: false);

  /// Plugins grouped by `suiteId` (sorted alphabetically by suite display name)
  /// for batch management in Settings.
  List<WebChipYamlSuiteGroup> get suites {
    final grouped = <String, List<WebChipYamlPlugin>>{};
    final displayNames = <String, String>{};
    for (final plugin in _plugins) {
      final sid = plugin.suiteId;
      if (sid == null || sid.isEmpty) continue;
      (grouped[sid] ??= <WebChipYamlPlugin>[]).add(plugin);
      if (plugin.suiteName != null && plugin.suiteName!.isNotEmpty) {
        displayNames[sid] ??= plugin.suiteName!;
      }
    }
    final result = <WebChipYamlSuiteGroup>[
      for (final entry in grouped.entries)
        WebChipYamlSuiteGroup(
          id: entry.key,
          name: displayNames[entry.key] ?? _humanizeSuiteId(entry.key),
          plugins: List<WebChipYamlPlugin>.unmodifiable(entry.value),
        ),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return List<WebChipYamlSuiteGroup>.unmodifiable(result);
  }

  /// Plugins that do not belong to any named suite/pack.
  List<WebChipYamlPlugin> get standalonePlugins =>
      _plugins.where((p) => p.suiteId == null || p.suiteId!.isEmpty).toList(
            growable: false,
          );

  bool get isWatching => _watchSub != null;
  bool get isLoading => _loading;
  int get lastParsedFileCount => _lastParsedFileCount;
  int get lastCacheHitCount => _lastCacheHitCount;

  static String _humanizeSuiteId(String suiteId) => suiteId
      .split(RegExp(r'[-_]+'))
      .where((w) => w.isNotEmpty)
      .map((w) => '${w[0].toUpperCase()}${w.substring(1)}')
      .join(' ');

  WebChipYamlPlugin? byId(String id) {
    for (final plugin in _plugins) {
      if (plugin.id == id || plugin.registryId == id) return plugin;
    }
    return null;
  }

  Future<List<File>> _collectSvgFiles(Directory dir, int depth) async {
    if (depth > _maxScanDepth) return const <File>[];
    final files = <File>[];
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          if (p.extension(entity.path).toLowerCase() == '.svg') {
            files.add(entity);
          }
        } else if (entity is Directory && depth < _maxScanDepth) {
          final name = p.basename(entity.path);
          if (name.startsWith('.') || _ignoredDirNames.contains(name)) {
            continue;
          }
          files.addAll(await _collectSvgFiles(entity, depth + 1));
        }
      }
    } catch (error) {
      debugPrint('WebChipYamlPluginManager._collectSvgFiles failed: $error');
    }
    return files;
  }

  Future<List<File>> _collectYamlFiles(Directory dir, int depth) async {
    if (depth > _maxScanDepth) return const <File>[];
    final files = <File>[];
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          final ext = p.extension(entity.path).toLowerCase();
          if (ext == '.yaml' || ext == '.yml') {
            files.add(entity);
          }
        } else if (entity is Directory && depth < _maxScanDepth) {
          final name = p.basename(entity.path);
          if (name.startsWith('.') || _ignoredDirNames.contains(name)) {
            continue;
          }
          files.addAll(await _collectYamlFiles(entity, depth + 1));
        }
      }
    } catch (error) {
      debugPrint('WebChipYamlPluginManager._collectYamlFiles failed: $error');
    }
    return files;
  }

  String? _inferSuiteIdFromPath(String filePath) {
    final rel = p.relative(filePath, from: pluginsDirPath);
    final parts = p.split(rel);
    if (parts.length >= 2) {
      final topDir = parts.first;
      if (topDir.isNotEmpty && topDir != '.' && topDir != '..') {
        return topDir;
      }
    }
    return null;
  }

  /// Recursively scans [pluginsDirPath] (up to 3 levels deep) for `*.yaml` /
  /// `*.yml` files using an incremental `(mtime, size)` stat cache so only
  /// modified files are re-parsed.
  Future<void> loadAll() async {
    if (_disposed) return;
    _loading = true;
    final dir = Directory(pluginsDirPath);
    if (!await dir.exists()) {
      _loading = false;
      _fileCache.clear();
      _lastParsedFileCount = 0;
      _lastCacheHitCount = 0;
      if (_plugins.isNotEmpty) {
        _plugins = const <WebChipYamlPlugin>[];
        notifyListeners();
      }
      return;
    }

    final yamlFiles = await _collectYamlFiles(dir, 0);
    final seenPaths = <String>{};
    var parsedCount = 0;
    var hitCount = 0;

    final loaded = await Future.wait<WebChipYamlPlugin>(
      yamlFiles.map((file) async {
        final normPath = p.normalize(file.path);
        seenPaths.add(normPath);
        try {
          final stat = await file.stat();
          final cached = _fileCache[normPath];
          if (cached != null &&
              cached.size == stat.size &&
              cached.modified == stat.modified) {
            hitCount++;
            return cached.plugin;
          }
          final content = await file.readAsString();
          parsedCount++;
          final plugin = WebChipYamlParser.parse(
            content,
            filePath: file.path,
            inferredSuiteId: _inferSuiteIdFromPath(file.path),
          );
          _fileCache[normPath] = _CachedPluginFile(
            modified: stat.modified,
            size: stat.size,
            plugin: plugin,
          );
          return plugin;
        } catch (error) {
          parsedCount++;
          final fallbackId = p.basenameWithoutExtension(file.path);
          return WebChipYamlPlugin(
            id: fallbackId,
            name: fallbackId,
            suiteId: _inferSuiteIdFromPath(file.path),
            match: const WebChipYamlMatchSpec(),
            rawYaml: '',
            filePath: file.path,
            parseError: 'Could not read plugin file: $error',
          );
        }
      }),
    );

    final hadRemoved = _fileCache.keys.any((k) => !seenPaths.contains(k));
    _fileCache.removeWhere((k, _) => !seenPaths.contains(k));

    loaded.sort((a, b) {
      final byPrio = b.priority.compareTo(a.priority);
      return byPrio != 0
          ? byPrio
          : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

    _loading = false;
    _lastParsedFileCount = parsedCount;
    _lastCacheHitCount = hitCount;
    if (_disposed) return;

    // Skip redundant notifications (e.g. OS watcher echo right after our own
    // write) when every single file was a stat-cache hit and nothing changed.
    final unchanged =
        parsedCount == 0 && !hadRemoved && loaded.length == _plugins.length;
    if (unchanged) return;

    _plugins = List<WebChipYamlPlugin>.unmodifiable(loaded);
    notifyListeners();
  }

  /// Starts watching [pluginsDirPath] (including nested suite folders) for
  /// external file additions, edits, or deletions and debounces hot-reloads.
  Future<void> startWatching() async {
    if (_disposed || _watchSub != null) return;
    try {
      final dir = Directory(pluginsDirPath);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      Stream<FileSystemEvent> stream;
      try {
        stream = dir.watch(recursive: true);
      } catch (_) {
        stream = dir.watch(recursive: false);
      }
      _watchSub = stream.listen(
        (event) {
          final ext = p.extension(event.path).toLowerCase();
          if (ext == '.svg') {
            // Invalidate stat cache so plugins referencing `iconFile:` pick up
            // updated sibling SVGs immediately.
            _fileCache.clear();
            _scheduleReload();
            return;
          }
          if (ext != '.yaml' && ext != '.yml' && event is! FileSystemDeleteEvent) {
            return;
          }
          _scheduleReload();
        },
        onError: (Object error) {
          debugPrint('WebChipYamlPluginManager watcher error: $error');
        },
      );
    } catch (error) {
      debugPrint('WebChipYamlPluginManager.startWatching failed: $error');
    }
  }

  void _scheduleReload() {
    if (_disposed) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounceDuration, () {
      if (!_disposed) unawaited(loadAll());
    });
  }

  Future<void> stopWatching() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    await _watchSub?.cancel();
    _watchSub = null;
  }

  /// Sanitizes [rawFileName] and ensures a `.yaml` or `.yml` extension.
  static String normalizeFileName(String rawFileName) {
    var base = p.basename(rawFileName.trim());
    if (base.isEmpty) base = 'custom-plugin.yaml';
    base = base.replaceAll(RegExp(r'[^a-zA-Z0-9._-]+'), '-');
    final lower = base.toLowerCase();
    if (!lower.endsWith('.yaml') && !lower.endsWith('.yml')) {
      base = '$base.yaml';
    }
    return base;
  }

  static String _normalizeSuiteDirName(String raw) {
    final cleaned = raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return cleaned.isEmpty ? 'suite' : cleaned;
  }

  /// Writes [yamlSource] to `<pluginsDirPath>/[suiteDir/]<fileName>` and
  /// immediately hot-reloads changed plugins. Preserves existing suite folders
  /// when editing a file already inside a suite subdirectory.
  Future<WebChipYamlPlugin> savePluginYaml({
    required String fileName,
    required String yamlSource,
    String? previousFilePath,
    String? suiteDirName,
  }) async {
    final safeName = normalizeFileName(fileName);
    final String targetDir;
    if (suiteDirName != null && suiteDirName.trim().isNotEmpty) {
      targetDir = p.join(pluginsDirPath, _normalizeSuiteDirName(suiteDirName));
    } else if (previousFilePath != null) {
      targetDir = p.dirname(previousFilePath);
    } else {
      targetDir = pluginsDirPath;
    }
    final dir = Directory(targetDir);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final targetPath = p.join(targetDir, safeName);
    await File(targetPath).writeAsString(yamlSource);
    _fileCache.remove(p.normalize(targetPath));

    // If the user renamed an existing plugin file, remove the old file cleanly.
    if (previousFilePath != null &&
        p.normalize(previousFilePath) != p.normalize(targetPath)) {
      final oldFile = File(previousFilePath);
      if (await oldFile.exists()) {
        await oldFile.delete();
      }
      _fileCache.remove(p.normalize(previousFilePath));
    }

    await loadAll();
    return _plugins.firstWhere(
      (plugin) =>
          plugin.filePath != null &&
          p.normalize(plugin.filePath!) == p.normalize(targetPath),
      orElse: () => WebChipYamlParser.parse(
        yamlSource,
        filePath: targetPath,
        inferredSuiteId: _inferSuiteIdFromPath(targetPath),
      ),
    );
  }

  /// Installs a built-in starter YAML preset and hot-loads it immediately.
  Future<WebChipYamlPlugin> installStarterPreset(
    WebChipYamlStarterPreset preset,
  ) =>
      savePluginYaml(fileName: preset.fileName, yamlSource: preset.yaml);

  /// Hot-loads or hot-unloads a single [pluginId] by toggling `enabled:` in its
  /// YAML file and immediately refreshing registries.
  Future<void> setPluginEnabled(String pluginId, bool enabled) async {
    final plugin = byId(pluginId);
    if (plugin == null || plugin.filePath == null) return;
    final updatedYaml = WebChipYamlParser.rewriteEnabledFlag(
      plugin.rawYaml,
      enabled,
    );
    await File(plugin.filePath!).writeAsString(updatedYaml);
    _fileCache.remove(p.normalize(plugin.filePath!));
    await loadAll();
  }

  /// Atomically hot-loads or hot-unloads EVERY plugin in [suiteId] with a
  /// single reload & registry notification pass.
  Future<void> setSuiteEnabled(String suiteId, bool enabled) async {
    final targets = _plugins
        .where(
          (p) => p.suiteId == suiteId && p.filePath != null && p.enabled != enabled,
        )
        .toList(growable: false);
    if (targets.isEmpty) return;
    await Future.wait(
      targets.map((plugin) async {
        final updatedYaml = WebChipYamlParser.rewriteEnabledFlag(
          plugin.rawYaml,
          enabled,
        );
        await File(plugin.filePath!).writeAsString(updatedYaml);
        _fileCache.remove(p.normalize(plugin.filePath!));
      }),
    );
    await loadAll();
  }

  /// Atomically enables or disables ALL installed YAML plugins in one pass.
  Future<void> setAllEnabled(bool enabled) async {
    final targets = _plugins
        .where((p) => p.filePath != null && p.enabled != enabled)
        .toList(growable: false);
    if (targets.isEmpty) return;
    await Future.wait(
      targets.map((plugin) async {
        final updatedYaml = WebChipYamlParser.rewriteEnabledFlag(
          plugin.rawYaml,
          enabled,
        );
        await File(plugin.filePath!).writeAsString(updatedYaml);
        _fileCache.remove(p.normalize(plugin.filePath!));
      }),
    );
    await loadAll();
  }

  /// Deletes [pluginId]'s `.yaml` file from disk and hot-unloads it.
  Future<void> deletePlugin(String pluginId) async {
    final plugin = byId(pluginId);
    if (plugin == null || plugin.filePath == null) return;
    final file = File(plugin.filePath!);
    if (await file.exists()) {
      await file.delete();
    }
    _fileCache.remove(p.normalize(plugin.filePath!));
    await _cleanupEmptyParentDir(p.dirname(plugin.filePath!));
    await loadAll();
  }

  /// Atomically deletes all `.yaml` files belonging to [suiteId] and removes
  /// any emptied suite folder in one reload pass.
  Future<void> deleteSuite(String suiteId) async {
    final targets = _plugins
        .where((p) => p.suiteId == suiteId && p.filePath != null)
        .toList(growable: false);
    if (targets.isEmpty) return;
    final parentDirs = <String>{};
    await Future.wait(
      targets.map((plugin) async {
        final file = File(plugin.filePath!);
        if (await file.exists()) {
          await file.delete();
        }
        _fileCache.remove(p.normalize(plugin.filePath!));
        parentDirs.add(p.dirname(plugin.filePath!));
      }),
    );
    for (final dirPath in parentDirs) {
      await _cleanupSuiteDirAssetsIfEmpty(dirPath);
    }
    await loadAll();
  }

  /// Removes orphaned `.svg` assets (e.g. `icons/*.svg`) and empty directories
  /// inside a suite folder once all `.yaml` / `.yml` files in it are deleted.
  Future<void> _cleanupSuiteDirAssetsIfEmpty(String dirPath) async {
    if (p.normalize(dirPath) == p.normalize(pluginsDirPath)) return;
    try {
      final dir = Directory(dirPath);
      if (!await dir.exists()) return;
      final remainingYamls = await _collectYamlFiles(dir, 0);
      if (remainingYamls.isNotEmpty) return;
      final svgFiles = await _collectSvgFiles(dir, 0);
      for (final svg in svgFiles) {
        if (await svg.exists()) {
          await svg.delete();
        }
      }
      // Remove now-empty subdirectories (e.g. `icons/`) before removing suite dir.
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is Directory && await entity.list().isEmpty) {
          await entity.delete();
        }
      }
      if (await dir.list().isEmpty) {
        await dir.delete();
      }
    } catch (_) {
      // Best-effort cleanup.
    }
  }

  Future<void> _cleanupEmptyParentDir(String dirPath) async {
    if (p.normalize(dirPath) == p.normalize(pluginsDirPath)) return;
    try {
      final dir = Directory(dirPath);
      if (await dir.exists() && await dir.list().isEmpty) {
        await dir.delete();
      }
    } catch (_) {
      // Best-effort cleanup.
    }
  }

  Future<void> _copyReferencedIconAssets({
    required String yamlContent,
    required String sourceFilePath,
    required String targetDir,
  }) async {
    final parsed = WebChipYamlParser.parse(yamlContent);
    final candidates = <String>{
      if (parsed.chip.iconFile != null) parsed.chip.iconFile!,
      if (parsed.chip.lightOverride?.iconFile != null)
        parsed.chip.lightOverride!.iconFile!,
      if (parsed.chip.darkOverride?.iconFile != null)
        parsed.chip.darkOverride!.iconFile!,
    };
    if (candidates.isEmpty) return;
    final srcBase = p.normalize(p.dirname(sourceFilePath));
    final dstBase = p.normalize(targetDir);
    for (final rel in candidates) {
      final trimmed = rel.trim();
      if (trimmed.isEmpty ||
          p.isAbsolute(trimmed) ||
          p.extension(trimmed).toLowerCase() != '.svg') {
        continue;
      }
      final srcIconPath = p.normalize(p.join(srcBase, trimmed));
      final dstIconPath = p.normalize(p.join(dstBase, trimmed));
      if (!p.isWithin(srcBase, srcIconPath) ||
          !p.isWithin(dstBase, dstIconPath)) {
        continue;
      }
      final srcIcon = File(srcIconPath);
      if (!await srcIcon.exists()) continue;
      if (await srcIcon.length() > WebChipYamlParser.maxSvgBytes) continue;
      await Directory(p.dirname(dstIconPath)).create(recursive: true);
      await File(dstIconPath).writeAsBytes(await srcIcon.readAsBytes());
    }
  }

  /// Imports an external `.yaml` / `.yml` file into [pluginsDirPath] and
  /// immediately hot-loads it (also copying any relative `chip.iconFile` SVG
  /// asset alongside it when present).
  Future<WebChipYamlPlugin?> importFromFile(
    String sourceFilePath, {
    String? targetSuiteDir,
  }) async {
    final source = File(sourceFilePath);
    if (!await source.exists()) return null;
    final content = await source.readAsString();
    final targetDir = (targetSuiteDir != null && targetSuiteDir.trim().isNotEmpty)
        ? p.join(pluginsDirPath, _normalizeSuiteDirName(targetSuiteDir))
        : pluginsDirPath;
    await _copyReferencedIconAssets(
      yamlContent: content,
      sourceFilePath: sourceFilePath,
      targetDir: targetDir,
    );
    final baseName = normalizeFileName(p.basename(sourceFilePath));
    return savePluginYaml(
      fileName: baseName,
      yamlSource: content,
      suiteDirName: targetSuiteDir,
    );
  }

  /// Batch-imports multiple `.yaml` / `.yml` files in a single write & hot-load
  /// pass (also copying any relative `chip.iconFile` SVG assets alongside them).
  Future<List<WebChipYamlPlugin>> importFiles(
    List<String> sourceFilePaths, {
    String? targetSuiteDir,
  }) async {
    if (sourceFilePaths.isEmpty) return const <WebChipYamlPlugin>[];
    final targetDir = (targetSuiteDir != null && targetSuiteDir.trim().isNotEmpty)
        ? p.join(pluginsDirPath, _normalizeSuiteDirName(targetSuiteDir))
        : pluginsDirPath;
    await Directory(targetDir).create(recursive: true);

    final importedPaths = <String>{};
    await Future.wait(
      sourceFilePaths.map((srcPath) async {
        final src = File(srcPath);
        if (!await src.exists()) return;
        final content = await src.readAsString();
        await _copyReferencedIconAssets(
          yamlContent: content,
          sourceFilePath: srcPath,
          targetDir: targetDir,
        );
        final destPath = p.join(targetDir, normalizeFileName(p.basename(srcPath)));
        await File(destPath).writeAsString(content);
        _fileCache.remove(p.normalize(destPath));
        importedPaths.add(p.normalize(destPath));
      }),
    );
    await loadAll();
    return _plugins
        .where(
          (plugin) =>
              plugin.filePath != null &&
              importedPaths.contains(p.normalize(plugin.filePath!)),
        )
        .toList(growable: false);
  }

  /// Batch-imports an entire directory of `.yaml` / `.yml` files (such as a
  /// suite folder like `polyglot-chips/suites/aliyun` OR a multi-suite root
  /// like `polyglot-chips/suites`) in a single atomic hot-load pass.
  Future<List<WebChipYamlPlugin>> importDirectory(
    String sourceDirPath, {
    String? suiteDirName,
  }) async {
    final sourceDir = Directory(sourceDirPath);
    if (!await sourceDir.exists()) return const <WebChipYamlPlugin>[];
    final files = await _collectYamlFiles(sourceDir, 0);
    if (files.isEmpty) return const <WebChipYamlPlugin>[];

    // Check if files live directly in `sourceDir` (single suite folder like
    // `.../aliyun/`) vs. inside subdirectories (multi-suite root like `.../suites/`).
    final hasRootYamls = files.any(
      (f) => p.normalize(p.dirname(f.path)) == p.normalize(sourceDir.path),
    );
    final defaultSuiteFolder = _normalizeSuiteDirName(
      suiteDirName ?? p.basename(sourceDir.path),
    );

    final importedPaths = <String>{};
    // Copy sibling `.svg` assets (e.g. `icons/*.svg`) BEFORE loading YAML files
    // so `chip.iconFile` references resolve cleanly on the very first load pass.
    final svgFiles = await _collectSvgFiles(sourceDir, 0);
    await Future.wait(
      svgFiles.map((srcSvg) async {
        final length = await srcSvg.length();
        if (length > WebChipYamlParser.maxSvgBytes) return;
        final rel = p.relative(srcSvg.path, from: sourceDir.path);
        final relParts = p.split(rel);
        final String destPath;
        if (hasRootYamls) {
          destPath = p.joinAll(<String>[
            pluginsDirPath,
            defaultSuiteFolder,
            ...relParts,
          ]);
        } else if (relParts.length >= 2) {
          final sub = _normalizeSuiteDirName(relParts.first);
          destPath = p.joinAll(<String>[
            pluginsDirPath,
            sub,
            ...relParts.skip(1),
          ]);
        } else {
          destPath = p.join(pluginsDirPath, p.basename(srcSvg.path));
        }
        await Directory(p.dirname(destPath)).create(recursive: true);
        await File(destPath).writeAsBytes(await srcSvg.readAsBytes());
      }),
    );

    await Future.wait(
      files.map((srcFile) async {
        final rel = p.relative(srcFile.path, from: sourceDir.path);
        final relParts = p.split(rel);
        final String destDir;
        if (relParts.length >= 2) {
          // Preserve nested suite subfolder (e.g. `suites/aliyun/sls.yaml` -> `aliyun/`).
          final sub = _normalizeSuiteDirName(relParts.first);
          destDir = p.join(pluginsDirPath, sub);
        } else if (hasRootYamls) {
          destDir = p.join(pluginsDirPath, defaultSuiteFolder);
        } else {
          destDir = pluginsDirPath;
        }
        await Directory(destDir).create(recursive: true);
        final destPath = p.join(destDir, normalizeFileName(p.basename(srcFile.path)));
        final content = await srcFile.readAsString();
        await File(destPath).writeAsString(content);
        _fileCache.remove(p.normalize(destPath));
        importedPaths.add(p.normalize(destPath));
      }),
    );

    await loadAll();
    return _plugins
        .where(
          (plugin) =>
              plugin.filePath != null &&
              importedPaths.contains(p.normalize(plugin.filePath!)),
        )
        .toList(growable: false);
  }

  @override
  void dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    unawaited(_watchSub?.cancel());
    _watchSub = null;
    super.dispose();
  }
}
