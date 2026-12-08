import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../services/web_chip_actions.dart';
import '../../services/web_chip_css_extractor.dart';
import '../../services/web_chip_yaml_plugin.dart';
import 'polyglot_theme.dart';

/// Builds a [LinearGradient] from a UI-free [WebChipYamlGradientSpec] using
/// standard CSS `linear-gradient()` degree semantics (`0°` = bottom→top,
/// `90°` = left→right, `135°` = top-left→bottom-right, `180°` = top→bottom).
LinearGradient buildWebChipLinearGradient(WebChipYamlGradientSpec spec) {
  final rad = spec.angleDeg * math.pi / 180.0;
  final dx = math.sin(rad);
  final dy = -math.cos(rad);
  return LinearGradient(
    begin: Alignment(-dx, -dy),
    end: Alignment(dx, dy),
    colors: [for (final argb in spec.colorArgbs) Color(argb)],
  );
}

/// Resolved inline chip / link badge visual properties shared by `_WebUrlChip`,
/// `_InlineDomainBadge`, and Settings' live preview sandbox so all surfaces
/// paint YAML pure/gradient fills, bounding boxes, and typography identically.
@immutable
final class ResolvedWebChipInlineVisuals {
  const ResolvedWebChipInlineVisuals({
    required this.hasCustomStyle,
    required this.backgroundColor,
    required this.backgroundGradient,
    required this.borderColor,
    required this.borderWidth,
    required this.borderRadius,
    required this.paddingX,
    required this.paddingY,
    required this.maxWidth,
    required this.textColor,
    required this.iconColor,
    required this.iconOverrideColor,
    required this.arrowColor,
    required this.badgeBackground,
    required this.badgeTextColor,
    required this.badgeRadius,
    required this.fontSize,
    required this.fontWeight,
    required this.mono,
    required this.showIcon,
    required this.showBadge,
    required this.showArrow,
  });

  final bool hasCustomStyle;
  final Color? backgroundColor;
  final LinearGradient? backgroundGradient;
  final Color borderColor;
  final double borderWidth;
  final double borderRadius;
  final double paddingX;
  final double paddingY;
  final double maxWidth;
  final Color textColor;
  final Color iconColor;
  final Color? iconOverrideColor;
  final Color arrowColor;
  final Color badgeBackground;
  final Color badgeTextColor;
  final double badgeRadius;
  final double fontSize;
  final FontWeight fontWeight;
  final bool mono;
  final bool showIcon;
  final bool showBadge;
  final bool showArrow;

  static ResolvedWebChipInlineVisuals resolve(
    WebChipYamlChipStyle? rawStyle, {
    required PolyglotColors colors,
    required bool isDark,
    required bool hovered,
    required bool expanded,
    bool compact = false,
  }) {
    final active = hovered || expanded;
    if (rawStyle == null || !rawStyle.hasVisualOverrides) {
      return ResolvedWebChipInlineVisuals(
        hasCustomStyle: false,
        backgroundColor: expanded
            ? colors.bgAccentSubtle.withValues(alpha: 0.42)
            : colors.bgSubtle,
        backgroundGradient: null,
        borderColor: active
            ? colors.accentPrimary.withValues(alpha: expanded ? 0.65 : 0.5)
            : colors.borderSubtle.withValues(alpha: compact ? 0.78 : 0.9),
        borderWidth: 1.0,
        borderRadius: compact ? 4.0 : 5.0,
        paddingX: compact ? 5.0 : 6.0,
        paddingY: compact ? 1.5 : 2.0,
        maxWidth: compact ? 196.0 : 310.0,
        textColor: active
            ? colors.accentPrimary
            : (compact ? colors.textMuted : colors.textPrimary),
        iconColor: active ? colors.accentPrimary : colors.textMuted,
        iconOverrideColor: null,
        arrowColor: compact
            ? (active ? colors.accentPrimary : colors.textMuted)
            : colors.accentPrimary,
        badgeBackground: colors.bgAccentSubtle,
        badgeTextColor: colors.accentPrimary,
        badgeRadius: 3.5,
        fontSize: compact ? 9.5 : 11.0,
        fontWeight: FontWeight.w500,
        mono: true,
        showIcon: true,
        showBadge: true,
        showArrow: true,
      );
    }

    final s = rawStyle.resolvedForBrightness(isDark: isDark);
    final palette = s.presetName != null
        ? WebChipYamlPresets.paletteByName(s.presetName!)
        : null;
    final mode =
        s.backgroundStyle ??
        (s.gradient != null
            ? WebChipColorStyle.gradient
            : (s.backgroundArgb != null || s.colorArgb != null || palette != null
                  ? WebChipColorStyle.pure
                  : WebChipColorStyle.tinted));

    Color? bgColor;
    LinearGradient? bgGradient;
    Color textColor;
    Color borderColor;
    Color badgeBg;
    Color badgeFg;
    double defaultBorderWidth = 1.0;

    switch (mode) {
      case WebChipColorStyle.gradient:
        final gradSpec =
            s.gradient ??
            (palette != null
                ? WebChipYamlGradientSpec(
                    colorArgbs: palette.gradientArgbs,
                    angleDeg: palette.angleDeg,
                  )
                : (s.colorArgb != null
                      ? WebChipYamlGradientSpec(
                          colorArgbs: <int>[
                            s.colorArgb!,
                            WebChipCardTheme._blendArgb(
                              s.colorArgb!,
                              isDark ? 0xFF000000 : 0xFFFFFFFF,
                              0.25,
                            ),
                          ],
                          angleDeg: 135,
                        )
                      : null));
        if (gradSpec != null) {
          bgGradient = buildWebChipLinearGradient(gradSpec);
          final firstStop = gradSpec.colorArgbs.first;
          final autoFg = Color(
            WebChipYamlParser.readableForegroundFor(firstStop),
          );
          textColor = s.textArgb != null ? Color(s.textArgb!) : autoFg;
          borderColor = s.borderArgb != null
              ? Color(s.borderArgb!)
              : autoFg.withValues(alpha: 0.28);
          badgeBg = s.badgeBackgroundArgb != null
              ? Color(s.badgeBackgroundArgb!)
              : autoFg.withValues(alpha: 0.22);
          badgeFg = s.badgeTextArgb != null ? Color(s.badgeTextArgb!) : autoFg;
        } else {
          bgColor = colors.bgSubtle;
          textColor = s.textArgb != null
              ? Color(s.textArgb!)
              : colors.textPrimary;
          borderColor = s.borderArgb != null
              ? Color(s.borderArgb!)
              : colors.borderSubtle;
          badgeBg = s.badgeBackgroundArgb != null
              ? Color(s.badgeBackgroundArgb!)
              : colors.bgAccentSubtle;
          badgeFg = s.badgeTextArgb != null
              ? Color(s.badgeTextArgb!)
              : colors.accentPrimary;
        }
      case WebChipColorStyle.pure:
        final baseArgb =
            s.backgroundArgb ?? s.colorArgb ?? palette?.pureArgb ?? colors.accentPrimary.toARGB32();
        bgColor = Color(baseArgb);
        final autoFg = Color(WebChipYamlParser.readableForegroundFor(baseArgb));
        textColor = s.textArgb != null ? Color(s.textArgb!) : autoFg;
        borderColor = s.borderArgb != null ? Color(s.borderArgb!) : bgColor;
        badgeBg = s.badgeBackgroundArgb != null
            ? Color(s.badgeBackgroundArgb!)
            : autoFg.withValues(alpha: 0.22);
        badgeFg = s.badgeTextArgb != null ? Color(s.badgeTextArgb!) : autoFg;
      case WebChipColorStyle.tinted:
        final accentArgb =
            s.colorArgb ?? s.backgroundArgb ?? palette?.pureArgb ?? colors.accentPrimary.toARGB32();
        final accent = Color(accentArgb);
        bgColor = s.backgroundArgb != null
            ? Color(s.backgroundArgb!)
            : accent.withValues(alpha: isDark ? 0.20 : 0.12);
        borderColor = s.borderArgb != null
            ? Color(s.borderArgb!)
            : accent.withValues(alpha: isDark ? 0.45 : 0.34);
        textColor = s.textArgb != null
            ? Color(s.textArgb!)
            : Color.lerp(
                accent,
                isDark ? Colors.white : Colors.black,
                isDark ? 0.45 : 0.28,
              )!;
        badgeBg = s.badgeBackgroundArgb != null
            ? Color(s.badgeBackgroundArgb!)
            : accent.withValues(alpha: isDark ? 0.30 : 0.18);
        badgeFg = s.badgeTextArgb != null ? Color(s.badgeTextArgb!) : textColor;
      case WebChipColorStyle.outlined:
        final accentArgb =
            s.borderArgb ?? s.colorArgb ?? palette?.pureArgb ?? colors.accentPrimary.toARGB32();
        final accent = Color(accentArgb);
        bgColor = s.backgroundArgb != null
            ? Color(s.backgroundArgb!)
            : Colors.transparent;
        borderColor = s.borderArgb != null ? Color(s.borderArgb!) : accent;
        defaultBorderWidth = 1.25;
        textColor = s.textArgb != null
            ? Color(s.textArgb!)
            : Color.lerp(
                accent,
                isDark ? Colors.white : Colors.black,
                isDark ? 0.38 : 0.20,
              )!;
        badgeBg = s.badgeBackgroundArgb != null
            ? Color(s.badgeBackgroundArgb!)
            : accent.withValues(alpha: 0.16);
        badgeFg = s.badgeTextArgb != null ? Color(s.badgeTextArgb!) : textColor;
    }

    if (active) {
      if (s.hoverBackgroundArgb != null) {
        bgColor = Color(s.hoverBackgroundArgb!);
        bgGradient = null;
      } else if (bgColor != null && bgGradient == null) {
        bgColor = Color.lerp(
          bgColor,
          isDark ? Colors.white : Colors.black,
          0.08,
        );
      }
      if (s.hoverTextArgb != null) {
        textColor = Color(s.hoverTextArgb!);
      }
      if (s.hoverBorderArgb != null) {
        borderColor = Color(s.hoverBorderArgb!);
      } else {
        borderColor = Color.lerp(
          borderColor,
          isDark ? Colors.white : Colors.black,
          0.18,
        )!;
      }
    }

    final iconColor = s.iconArgb != null ? Color(s.iconArgb!) : textColor;
    final arrowColor = s.arrowArgb != null
        ? Color(s.arrowArgb!)
        : textColor.withValues(alpha: 0.85);
    final weight = switch (s.fontWeight) {
      WebChipYamlFontWeight.normal => FontWeight.w400,
      WebChipYamlFontWeight.medium => FontWeight.w500,
      WebChipYamlFontWeight.semibold => FontWeight.w600,
      WebChipYamlFontWeight.bold => FontWeight.w700,
      null => FontWeight.w500,
    };

    final radius = s.borderRadius ?? (compact ? 4.0 : 5.0);
    final padX = s.paddingX != null
        ? (compact ? (s.paddingX! * 0.78).clamp(3.0, 14.0) : s.paddingX!)
        : (compact ? 5.0 : 6.0);
    final padY = s.paddingY != null
        ? (compact ? (s.paddingY! * 0.75).clamp(1.0, 8.0) : s.paddingY!)
        : (compact ? 1.5 : 2.0);
    final fontSize = s.fontSize != null
        ? (compact ? (s.fontSize! - 1.5).clamp(8.5, 14.0) : s.fontSize!)
        : (compact ? 9.5 : 11.0);

    return ResolvedWebChipInlineVisuals(
      hasCustomStyle: true,
      backgroundColor: bgGradient == null ? bgColor : null,
      backgroundGradient: bgGradient,
      borderColor: borderColor,
      borderWidth: s.borderWidth ?? defaultBorderWidth,
      borderRadius: radius,
      paddingX: padX,
      paddingY: padY,
      maxWidth: compact
          ? (s.maxWidth != null ? (s.maxWidth! * 0.65).clamp(110.0, 260.0) : 196.0)
          : (s.maxWidth ?? 310.0),
      textColor: textColor,
      iconColor: iconColor,
      iconOverrideColor: s.iconArgb != null ? Color(s.iconArgb!) : null,
      arrowColor: arrowColor,
      badgeBackground: badgeBg,
      badgeTextColor: badgeFg,
      badgeRadius: s.badgeRadius ?? 3.5,
      fontSize: fontSize,
      fontWeight: weight,
      mono: s.mono ?? true,
      showIcon: s.showIcon ?? true,
      showBadge: s.showBadge ?? true,
      showArrow: s.showArrow ?? true,
    );
  }
}

/// Structural accent geometry distinguishing website card families so adjacent
/// cards never look like clones of each other.
enum WebChipCardAccentShape {
  /// No decorative stripe — relies on crisp surface contrast & hairline border
  /// (e.g. GitHub Primer, Linear obsidian, Wikipedia editorial).
  none,

  /// Clean 3px top accent stripe (solid or multi-stop gradient, e.g. GitLab
  /// Tanuki gradient, Figma 4-color spectrum, npm crimson, arXiv crimson).
  topBar,

  /// Clean 3px leading left vertical rail (e.g. Jira Atlassian blue,
  /// Stack Overflow orange, Notion warm ink).
  leftRail,
}

/// How live metrics are laid out inside the card body to match each website's
/// native information architecture.
enum WebChipMetricsLayout {
  /// Compact horizontal badges (default / Linear properties / general).
  pills,

  /// GitHub Primer diff-aware bar: highlights `+additions` (green) &
  /// `-deletions` (red) with 5 miniature diff blocks alongside stat counters.
  githubDiffBar,

  /// GitLab Pajamas branch transfer (`src → dst`) + circular pipeline indicator.
  gitlabPipelineBar,

  /// pub.dev / package registry 3-column boxed KPI scoreboard (bold accent
  /// values stacked above tiny uppercase captions).
  packageScoreboard,

  /// Editorial inline tabular strip separated by middle dots (arXiv, HN, Wiki).
  editorialStrip,
}

/// Complete site-native visual identity for an interactive website chip card.
///
/// Cards are deliberately **flat and border-defined** (zero drop shadow) and
/// borrow real surface tones, header chrome, typography accents, metric
/// layouts, and primary CTA colors from the target website.
@immutable
final class WebChipCardTheme {
  const WebChipCardTheme({
    required this.id,
    required this.surface,
    required this.headerBg,
    required this.footerBg,
    required this.border,
    required this.divider,
    required this.headerText,
    required this.headerMuted,
    required this.bodyTitle,
    required this.bodySubtitle,
    required this.bodyText,
    required this.bodyMuted,
    required this.primaryBg,
    required this.primaryFg,
    required this.secondaryBg,
    required this.secondaryFg,
    required this.secondaryBorder,
    required this.badgeBg,
    required this.badgeFg,
    required this.metricBg,
    required this.metricBorder,
    required this.metricValueColor,
    required this.metricLabelColor,
    required this.statusOkFg,
    required this.statusWarnFg,
    required this.statusDangerFg,
    required this.statusInfoFg,
    required this.statusNeutralFg,
    this.headerIconColor,
    this.solidStatusPill = false,
    this.borderRadius = 10,
    this.buttonRadius = 6,
    this.accentShape = WebChipCardAccentShape.none,
    this.accentColors = const [],
    this.metricsLayout = WebChipMetricsLayout.pills,
    this.serifTitle = false,
    this.monoTitle = false,
    this.titleBottomRule = false,
    this.uppercaseStatus = false,
    this.isDarkSurface = false,
    this.surfaceGradient,
    this.headerGradient,
    this.primaryButtonGradient,
    this.borderWidth = 1.0,
    this.accentThickness = 3.0,
    this.bodyPaddingX = 14.0,
    this.bodyPaddingY = 12.0,
    this.buttonBorderWidth = 1.0,
    this.buttonPaddingX,
    this.buttonPaddingY,
    this.buttonStyle,
    this.primaryButtonBorder,
    this.hideOpenButton = false,
    this.openButtonLabel,
    this.openButtonIcon,
  });

  final String id;

  // Surfaces & borders (zero drop shadows — crisp border hierarchy only)
  final Color surface;
  final Color headerBg;
  final Color footerBg;
  final Color border;
  final Color divider;

  // Header typography & icon tint
  final Color headerText;
  final Color headerMuted;
  final Color? headerIconColor;

  // Body typography
  final Color bodyTitle;
  final Color bodySubtitle;
  final Color bodyText;
  final Color bodyMuted;

  // Primary ("Open") & secondary (site hot-path) footer buttons
  final Color primaryBg;
  final Color primaryFg;
  final Color secondaryBg;
  final Color secondaryFg;
  final Color secondaryBorder;

  // Kind badge (PR / MR / Package / Issue / Paper)
  final Color badgeBg;
  final Color badgeFg;

  // Metrics styling
  final Color metricBg;
  final Color metricBorder;
  final Color metricValueColor;
  final Color metricLabelColor;

  // Semantic status colors tailored to site palette (e.g. GitHub green/purple)
  final Color statusOkFg;
  final Color statusWarnFg;
  final Color statusDangerFg;
  final Color statusInfoFg;
  final Color statusNeutralFg;

  /// When true (e.g. GitHub Primer PR state pill), status pill uses a solid
  /// saturated fill with crisp white text instead of a subtle translucent tint.
  final bool solidStatusPill;

  final double borderRadius;
  final double buttonRadius;
  final WebChipCardAccentShape accentShape;
  final List<Color> accentColors;
  final WebChipMetricsLayout metricsLayout;

  /// Use serif editorial headline styling (arXiv, Wikipedia).
  final bool serifTitle;

  /// Use monospace specification headline styling (IETF RFC).
  final bool monoTitle;

  /// Draw a crisp hairline rule directly under the title (Wikipedia style).
  final bool titleBottomRule;

  /// Render status labels uppercase (Jira / Atlassian lozenge style).
  final bool uppercaseStatus;

  /// True when the card's body surface itself is dark (e.g. Linear obsidian or
  /// any card in app dark mode).
  final bool isDarkSurface;

  /// Optional YAML plugin gradient & bounding overrides.
  final LinearGradient? surfaceGradient;
  final LinearGradient? headerGradient;
  final LinearGradient? primaryButtonGradient;
  final double borderWidth;
  final double accentThickness;
  final double bodyPaddingX;
  final double bodyPaddingY;
  final double buttonBorderWidth;
  final double? buttonPaddingX;
  final double? buttonPaddingY;
  final WebChipButtonVisualStyle? buttonStyle;
  final Color? primaryButtonBorder;
  final bool hideOpenButton;
  final String? openButtonLabel;
  final WebChipActionIcon? openButtonIcon;

  /// Returns a copy of this card theme with any non-null properties overridden.
  WebChipCardTheme copyWith({
    String? id,
    Color? surface,
    Color? headerBg,
    Color? footerBg,
    Color? border,
    Color? divider,
    Color? headerText,
    Color? headerMuted,
    Color? headerIconColor,
    Color? bodyTitle,
    Color? bodySubtitle,
    Color? bodyText,
    Color? bodyMuted,
    Color? primaryBg,
    Color? primaryFg,
    Color? secondaryBg,
    Color? secondaryFg,
    Color? secondaryBorder,
    Color? badgeBg,
    Color? badgeFg,
    Color? metricBg,
    Color? metricBorder,
    Color? metricValueColor,
    Color? metricLabelColor,
    Color? statusOkFg,
    Color? statusWarnFg,
    Color? statusDangerFg,
    Color? statusInfoFg,
    Color? statusNeutralFg,
    bool? solidStatusPill,
    double? borderRadius,
    double? buttonRadius,
    WebChipCardAccentShape? accentShape,
    List<Color>? accentColors,
    WebChipMetricsLayout? metricsLayout,
    bool? serifTitle,
    bool? monoTitle,
    bool? titleBottomRule,
    bool? uppercaseStatus,
    bool? isDarkSurface,
    LinearGradient? surfaceGradient,
    LinearGradient? headerGradient,
    LinearGradient? primaryButtonGradient,
    double? borderWidth,
    double? accentThickness,
    double? bodyPaddingX,
    double? bodyPaddingY,
    double? buttonBorderWidth,
    double? buttonPaddingX,
    double? buttonPaddingY,
    WebChipButtonVisualStyle? buttonStyle,
    Color? primaryButtonBorder,
    bool? hideOpenButton,
    String? openButtonLabel,
    WebChipActionIcon? openButtonIcon,
  }) => WebChipCardTheme(
    id: id ?? this.id,
    surface: surface ?? this.surface,
    headerBg: headerBg ?? this.headerBg,
    footerBg: footerBg ?? this.footerBg,
    border: border ?? this.border,
    divider: divider ?? this.divider,
    headerText: headerText ?? this.headerText,
    headerMuted: headerMuted ?? this.headerMuted,
    headerIconColor: headerIconColor ?? this.headerIconColor,
    bodyTitle: bodyTitle ?? this.bodyTitle,
    bodySubtitle: bodySubtitle ?? this.bodySubtitle,
    bodyText: bodyText ?? this.bodyText,
    bodyMuted: bodyMuted ?? this.bodyMuted,
    primaryBg: primaryBg ?? this.primaryBg,
    primaryFg: primaryFg ?? this.primaryFg,
    secondaryBg: secondaryBg ?? this.secondaryBg,
    secondaryFg: secondaryFg ?? this.secondaryFg,
    secondaryBorder: secondaryBorder ?? this.secondaryBorder,
    badgeBg: badgeBg ?? this.badgeBg,
    badgeFg: badgeFg ?? this.badgeFg,
    metricBg: metricBg ?? this.metricBg,
    metricBorder: metricBorder ?? this.metricBorder,
    metricValueColor: metricValueColor ?? this.metricValueColor,
    metricLabelColor: metricLabelColor ?? this.metricLabelColor,
    statusOkFg: statusOkFg ?? this.statusOkFg,
    statusWarnFg: statusWarnFg ?? this.statusWarnFg,
    statusDangerFg: statusDangerFg ?? this.statusDangerFg,
    statusInfoFg: statusInfoFg ?? this.statusInfoFg,
    statusNeutralFg: statusNeutralFg ?? this.statusNeutralFg,
    solidStatusPill: solidStatusPill ?? this.solidStatusPill,
    borderRadius: borderRadius ?? this.borderRadius,
    buttonRadius: buttonRadius ?? this.buttonRadius,
    accentShape: accentShape ?? this.accentShape,
    accentColors: accentColors ?? this.accentColors,
    metricsLayout: metricsLayout ?? this.metricsLayout,
    serifTitle: serifTitle ?? this.serifTitle,
    monoTitle: monoTitle ?? this.monoTitle,
    titleBottomRule: titleBottomRule ?? this.titleBottomRule,
    uppercaseStatus: uppercaseStatus ?? this.uppercaseStatus,
    isDarkSurface: isDarkSurface ?? this.isDarkSurface,
    surfaceGradient: surfaceGradient ?? this.surfaceGradient,
    headerGradient: headerGradient ?? this.headerGradient,
    primaryButtonGradient: primaryButtonGradient ?? this.primaryButtonGradient,
    borderWidth: borderWidth ?? this.borderWidth,
    accentThickness: accentThickness ?? this.accentThickness,
    bodyPaddingX: bodyPaddingX ?? this.bodyPaddingX,
    bodyPaddingY: bodyPaddingY ?? this.bodyPaddingY,
    buttonBorderWidth: buttonBorderWidth ?? this.buttonBorderWidth,
    buttonPaddingX: buttonPaddingX ?? this.buttonPaddingX,
    buttonPaddingY: buttonPaddingY ?? this.buttonPaddingY,
    buttonStyle: buttonStyle ?? this.buttonStyle,
    primaryButtonBorder: primaryButtonBorder ?? this.primaryButtonBorder,
    hideOpenButton: hideOpenButton ?? this.hideOpenButton,
    openButtonLabel: openButtonLabel ?? this.openButtonLabel,
    openButtonIcon: openButtonIcon ?? this.openButtonIcon,
  );

  /// Layers a YAML plugin's [WebChipYamlCardStyle] cleanly on top of this base
  /// theme so concise YAML overrides (e.g. just `headerGradient` or
  /// `buttonRadius`) preserve every unset site-native token.
  WebChipCardTheme applyYamlOverlay(
    WebChipYamlPlugin plugin, {
    required bool isDark,
  }) {
    final c = plugin.card.resolvedForBrightness(isDark: isDark);
    if (!c.hasOverrides) return this;

    final palette = c.presetName != null
        ? WebChipYamlPresets.paletteByName(c.presetName!)
        : null;
    final brandArgb = c.colorArgb ?? palette?.pureArgb;

    final LinearGradient? resolvedSurfaceGrad = c.surfaceGradient != null
        ? buildWebChipLinearGradient(c.surfaceGradient!)
        : null;
    LinearGradient? resolvedHeaderGrad = c.headerGradient != null
        ? buildWebChipLinearGradient(c.headerGradient!)
        : null;
    LinearGradient? resolvedPrimaryBtnGrad = c.primaryButtonGradient != null
        ? buildWebChipLinearGradient(c.primaryButtonGradient!)
        : null;

    Color? resolvedHeaderBg =
        c.headerBackgroundArgb != null ? Color(c.headerBackgroundArgb!) : null;
    Color? resolvedPrimaryBg = c.primaryButtonBackgroundArgb != null
        ? Color(c.primaryButtonBackgroundArgb!)
        : null;
    Color? resolvedPrimaryFg = c.primaryButtonTextArgb != null
        ? Color(c.primaryButtonTextArgb!)
        : null;
    Color? resolvedHeaderText =
        c.headerTextArgb != null ? Color(c.headerTextArgb!) : null;
    Color? resolvedHeaderMuted =
        c.headerMutedArgb != null ? Color(c.headerMutedArgb!) : null;
    Color? resolvedHeaderIcon =
        c.headerIconArgb != null ? Color(c.headerIconArgb!) : null;
    Color? resolvedBadgeBg =
        c.badgeBackgroundArgb != null ? Color(c.badgeBackgroundArgb!) : null;
    Color? resolvedBadgeFg =
        c.badgeTextArgb != null ? Color(c.badgeTextArgb!) : null;
    List<Color>? resolvedAccentColors = c.accentArgbs != null
        ? [for (final argb in c.accentArgbs!) Color(argb)]
        : null;
    final WebChipCardAccentShape? resolvedAccentShape = switch (c.accentShape) {
      WebChipYamlAccentShape.none => WebChipCardAccentShape.none,
      WebChipYamlAccentShape.topBar => WebChipCardAccentShape.topBar,
      WebChipYamlAccentShape.leftRail => WebChipCardAccentShape.leftRail,
      null => null,
    };

    if (palette != null) {
      if (c.backgroundStyle == WebChipColorStyle.gradient &&
          resolvedHeaderGrad == null) {
        resolvedHeaderGrad = buildWebChipLinearGradient(
          WebChipYamlGradientSpec(
            colorArgbs: palette.gradientArgbs,
            angleDeg: palette.angleDeg,
          ),
        );
      }
      resolvedPrimaryBtnGrad ??=
          c.buttonStyle == WebChipButtonVisualStyle.gradient
          ? buildWebChipLinearGradient(
              WebChipYamlGradientSpec(
                colorArgbs: palette.gradientArgbs,
                angleDeg: palette.angleDeg,
              ),
            )
          : null;
      resolvedAccentColors ??= [
        for (final argb in palette.gradientArgbs) Color(argb),
      ];
    }

    if (brandArgb != null) {
      resolvedPrimaryBg ??= Color(brandArgb);
      resolvedPrimaryFg ??=
          Color(WebChipYamlParser.readableForegroundFor(brandArgb));
      resolvedAccentColors ??= <Color>[Color(brandArgb)];
      if (c.backgroundStyle == WebChipColorStyle.pure &&
          resolvedHeaderBg == null &&
          resolvedHeaderGrad == null) {
        resolvedHeaderBg = Color(brandArgb);
        final headerFgArgb = WebChipYamlParser.readableForegroundFor(brandArgb);
        resolvedHeaderText ??= Color(headerFgArgb);
        resolvedHeaderMuted ??= Color(headerFgArgb).withValues(alpha: 0.78);
        resolvedHeaderIcon ??= Color(headerFgArgb);
        resolvedBadgeBg ??= Color(headerFgArgb).withValues(alpha: 0.18);
        resolvedBadgeFg ??= Color(headerFgArgb);
      }
    }

    // If a custom gradient header was given without explicit header text colors,
    // pick readable contrast against the first gradient stop; when headerText
    // IS explicitly provided (e.g. `#FFFFFF`), inherit it for header badges too.
    if (resolvedHeaderGrad != null) {
      final firstStop = resolvedHeaderGrad.colors.first.toARGB32();
      final fgArgb = WebChipYamlParser.readableForegroundFor(firstStop);
      resolvedHeaderBg ??= Color(firstStop);
      resolvedHeaderText ??= Color(fgArgb);
      final effectiveHeaderFg = resolvedHeaderText;
      resolvedHeaderMuted ??= effectiveHeaderFg.withValues(alpha: 0.8);
      resolvedHeaderIcon ??= effectiveHeaderFg;
      resolvedBadgeBg ??= effectiveHeaderFg.withValues(alpha: 0.2);
      resolvedBadgeFg ??= effectiveHeaderFg;
    } else if (c.headerBackgroundArgb != null) {
      final fgArgb =
          WebChipYamlParser.readableForegroundFor(c.headerBackgroundArgb!);
      resolvedHeaderText ??= Color(fgArgb);
      final effectiveHeaderFg = resolvedHeaderText;
      resolvedHeaderMuted ??= effectiveHeaderFg.withValues(alpha: 0.78);
      resolvedHeaderIcon ??= effectiveHeaderFg;
      resolvedBadgeBg ??= effectiveHeaderFg.withValues(alpha: 0.18);
      resolvedBadgeFg ??= effectiveHeaderFg;
    }

    if (resolvedPrimaryBtnGrad != null) {
      final firstStop = resolvedPrimaryBtnGrad.colors.first.toARGB32();
      resolvedPrimaryBg ??= Color(firstStop);
      resolvedPrimaryFg ??=
          Color(WebChipYamlParser.readableForegroundFor(firstStop));
    } else if (c.primaryButtonBackgroundArgb != null) {
      resolvedPrimaryFg ??= Color(
        WebChipYamlParser.readableForegroundFor(c.primaryButtonBackgroundArgb!),
      );
    }

    final resolvedSurface =
        c.surfaceArgb != null ? Color(c.surfaceArgb!) : null;
    final resolvedIsDark = resolvedSurface != null
        ? WebChipCssExtractor.relativeLuminance(resolvedSurface.toARGB32()) <
              0.25
        : (resolvedSurfaceGrad != null
              ? WebChipCssExtractor.relativeLuminance(
                      resolvedSurfaceGrad.colors.first.toARGB32(),
                    ) <
                    0.25
              : null);

    final resolvedMetricsLayout = switch (c.metricsLayout) {
      WebChipYamlMetricsLayout.pills => WebChipMetricsLayout.pills,
      WebChipYamlMetricsLayout.githubDiffBar =>
        WebChipMetricsLayout.githubDiffBar,
      WebChipYamlMetricsLayout.gitlabPipelineBar =>
        WebChipMetricsLayout.gitlabPipelineBar,
      WebChipYamlMetricsLayout.packageScoreboard =>
        WebChipMetricsLayout.packageScoreboard,
      WebChipYamlMetricsLayout.editorialStrip =>
        WebChipMetricsLayout.editorialStrip,
      null => null,
    };

    return copyWith(
      id: plugin.registryId,
      surface: resolvedSurface,
      surfaceGradient: resolvedSurfaceGrad,
      headerBg: resolvedHeaderBg,
      headerGradient: resolvedHeaderGrad,
      headerText: resolvedHeaderText,
      headerMuted: resolvedHeaderMuted,
      headerIconColor: resolvedHeaderIcon,
      footerBg: c.footerBackgroundArgb != null
          ? Color(c.footerBackgroundArgb!)
          : null,
      border: c.borderArgb != null ? Color(c.borderArgb!) : null,
      borderWidth: c.borderWidth,
      divider: c.dividerArgb != null ? Color(c.dividerArgb!) : null,
      borderRadius: c.borderRadius,
      bodyPaddingX: c.paddingX,
      bodyPaddingY: c.paddingY,
      accentShape: resolvedAccentShape ??
          (resolvedAccentColors != null &&
                  accentShape == WebChipCardAccentShape.none &&
                  resolvedHeaderGrad == null
              ? WebChipCardAccentShape.topBar
              : null),
      accentColors: resolvedAccentColors,
      accentThickness: c.accentThickness,
      bodyTitle: c.titleArgb != null ? Color(c.titleArgb!) : null,
      bodySubtitle: c.subtitleArgb != null ? Color(c.subtitleArgb!) : null,
      bodyText: c.bodyArgb != null ? Color(c.bodyArgb!) : null,
      bodyMuted: c.mutedArgb != null ? Color(c.mutedArgb!) : null,
      serifTitle: c.serifTitle,
      monoTitle: c.monoTitle,
      titleBottomRule: c.titleBottomRule,
      uppercaseStatus: c.uppercaseStatus,
      solidStatusPill: c.solidStatusPill,
      metricsLayout: resolvedMetricsLayout,
      badgeBg: resolvedBadgeBg,
      badgeFg: resolvedBadgeFg,
      metricBg: c.metricBackgroundArgb != null
          ? Color(c.metricBackgroundArgb!)
          : null,
      metricBorder: c.metricBorderArgb != null
          ? Color(c.metricBorderArgb!)
          : null,
      metricValueColor: c.metricValueArgb != null
          ? Color(c.metricValueArgb!)
          : null,
      metricLabelColor: c.metricLabelArgb != null
          ? Color(c.metricLabelArgb!)
          : null,
      statusOkFg: c.statusOkArgb != null ? Color(c.statusOkArgb!) : null,
      statusWarnFg: c.statusWarnArgb != null ? Color(c.statusWarnArgb!) : null,
      statusDangerFg:
          c.statusDangerArgb != null ? Color(c.statusDangerArgb!) : null,
      statusInfoFg: c.statusInfoArgb != null ? Color(c.statusInfoArgb!) : null,
      statusNeutralFg:
          c.statusNeutralArgb != null ? Color(c.statusNeutralArgb!) : null,
      primaryBg: resolvedPrimaryBg,
      primaryFg: resolvedPrimaryFg,
      primaryButtonGradient: resolvedPrimaryBtnGrad,
      primaryButtonBorder: c.primaryButtonBorderArgb != null
          ? Color(c.primaryButtonBorderArgb!)
          : null,
      secondaryBg: c.secondaryButtonBackgroundArgb != null
          ? Color(c.secondaryButtonBackgroundArgb!)
          : null,
      secondaryFg: c.secondaryButtonTextArgb != null
          ? Color(c.secondaryButtonTextArgb!)
          : null,
      secondaryBorder: c.secondaryButtonBorderArgb != null
          ? Color(c.secondaryButtonBorderArgb!)
          : null,
      buttonStyle: c.buttonStyle,
      buttonRadius: c.buttonRadius,
      buttonBorderWidth: c.buttonBorderWidth,
      buttonPaddingX: c.buttonPaddingX,
      buttonPaddingY: c.buttonPaddingY,
      hideOpenButton: c.hideOpenButton,
      openButtonLabel: c.openButtonLabel,
      openButtonIcon: c.openButtonIcon,
      isDarkSurface: resolvedIsDark,
    );
  }

  /// True when the card's header strip itself is dark (e.g. pub.dev `#1C2834`,
  /// arXiv `#B31B1B`, PyPI `#006DAD`, Linear `#161718`, or extracted dark nav).
  bool get headerIsDark =>
      WebChipCssExtractor.relativeLuminance(headerBg.toARGB32()) < 0.34;

  /// Default fallback theme harmonized with Polyglot's active light/dark theme.
  factory WebChipCardTheme.fallback(PolyglotColors colors, {required bool isDark}) =>
      WebChipCardTheme(
        id: 'default',
        surface: colors.bgCanvas,
        headerBg: colors.bgElevated,
        footerBg: colors.bgSubtle,
        border: colors.borderStrong,
        divider: colors.borderSubtle,
        headerText: colors.textSecondary,
        headerMuted: colors.textMuted,
        bodyTitle: colors.textPrimary,
        bodySubtitle: colors.textMuted,
        bodyText: colors.textSecondary,
        bodyMuted: colors.textMuted,
        primaryBg: colors.accentPrimary,
        primaryFg: Colors.white,
        secondaryBg: colors.bgCanvas,
        secondaryFg: colors.textSecondary,
        secondaryBorder: colors.borderSubtle,
        badgeBg: colors.bgAccentSubtle,
        badgeFg: colors.accentPrimary,
        metricBg: colors.bgSubtle,
        metricBorder: colors.borderSubtle,
        metricValueColor: colors.textPrimary,
        metricLabelColor: colors.textMuted,
        statusOkFg: colors.statusOk,
        statusWarnFg: isDark ? const Color(0xFFF59E0B) : const Color(0xFFD97706),
        statusDangerFg: colors.statusDanger,
        statusInfoFg: colors.accentPrimary,
        statusNeutralFg: colors.textMuted,
        isDarkSurface: isDark,
      );

  /// Synthesizes a safe, WCAG-AA contrast-verified site-native card theme
  /// directly from [WebChipExtractedCssTokens] scraped from a target website's
  /// live HTML/CSS (`theme-color`, `:root` variables, `body`/`header`/`a`).
  factory WebChipCardTheme.fromExtractedCss(
    WebChipExtractedCssTokens css, {
    required PolyglotColors appColors,
    required bool isDark,
  }) {
    final useDarkSurface = css.isNaturallyDark || isDark;
    final rawBg = css.backgroundArgb;
    final surfaceArgb = (rawBg != null &&
            ((useDarkSurface && WebChipCssExtractor.relativeLuminance(rawBg) < 0.16) ||
                (!useDarkSurface && WebChipCssExtractor.relativeLuminance(rawBg) > 0.72)))
        ? (0xFF000000 | (rawBg & 0x00FFFFFF))
        : (useDarkSurface ? 0xFF14161B : 0xFFFFFFFF);

    final rawAccent = css.primaryAccentArgb;
    final accentArgb = rawAccent != null
        ? _ensureReadableAccent(rawAccent, onSurfaceArgb: surfaceArgb)
        : (useDarkSurface ? 0xFF60A5FA : 0xFF2563EB);

    final rawHeader = css.headerBgArgb ??
        (useDarkSurface ? css.themeColorDarkArgb : css.themeColorLightArgb);
    final bool useColoredBannerHeader =
        rawHeader != null &&
        WebChipCssExtractor.contrastRatio(rawHeader, surfaceArgb) >= 1.8 &&
        WebChipCssExtractor.relativeLuminance(rawHeader) < 0.55;

    final int headerBgArgb;
    if (useColoredBannerHeader) {
      headerBgArgb = 0xFF000000 | (rawHeader & 0x00FFFFFF);
    } else if (rawHeader != null &&
        ((useDarkSurface && WebChipCssExtractor.relativeLuminance(rawHeader) < 0.22) ||
            (!useDarkSurface && WebChipCssExtractor.relativeLuminance(rawHeader) > 0.80))) {
      headerBgArgb = 0xFF000000 | (rawHeader & 0x00FFFFFF);
    } else {
      headerBgArgb = _blendArgb(surfaceArgb, accentArgb, useDarkSurface ? 0.09 : 0.05);
    }

    final headerLum = WebChipCssExtractor.relativeLuminance(headerBgArgb);
    final headerTextArgb = headerLum < 0.42 ? 0xFFF8FAFC : 0xFF181C22;
    final headerMutedArgb = headerLum < 0.42 ? 0xFFC5CEDB : 0xFF5D6674;

    final bodyTitleArgb = _ensureTextContrast(
      css.textPrimaryArgb ?? (useDarkSurface ? 0xFFF4F6F9 : 0xFF151920),
      backgroundArgb: surfaceArgb,
      fallback: useDarkSurface ? 0xFFF4F6F9 : 0xFF151920,
      minRatio: 7.0,
    );
    final bodyTextArgb = _ensureTextContrast(
      css.textPrimaryArgb ?? (useDarkSurface ? 0xFFC9D0DC : 0xFF3A424E),
      backgroundArgb: surfaceArgb,
      fallback: useDarkSurface ? 0xFFC9D0DC : 0xFF3A424E,
      minRatio: 4.8,
    );
    final bodyMutedArgb = _ensureTextContrast(
      css.textMutedArgb ?? (useDarkSurface ? 0xFF8C95A6 : 0xFF667080),
      backgroundArgb: surfaceArgb,
      fallback: useDarkSurface ? 0xFF8C95A6 : 0xFF667080,
      minRatio: 4.5,
    );

    final primaryFgArgb =
        WebChipCssExtractor.contrastRatio(accentArgb, 0xFFFFFFFF) >= 4.2
        ? 0xFFFFFFFF
        : 0xFF111317;

    final rawBorder = css.borderArgb;
    final borderArgb =
        (rawBorder != null &&
            WebChipCssExtractor.contrastRatio(rawBorder, surfaceArgb) >= 1.25 &&
            WebChipCssExtractor.contrastRatio(rawBorder, surfaceArgb) <= 3.5)
        ? (0xFF000000 | (rawBorder & 0x00FFFFFF))
        : (useDarkSurface
              ? _blendArgb(surfaceArgb, 0xFFFFFFFF, 0.16)
              : _blendArgb(surfaceArgb, 0xFF000000, 0.14));

    final dividerArgb = useDarkSurface
        ? _blendArgb(surfaceArgb, 0xFFFFFFFF, 0.10)
        : _blendArgb(surfaceArgb, 0xFF000000, 0.08);
    final footerBgArgb = useDarkSurface
        ? _blendArgb(surfaceArgb, 0xFFFFFFFF, 0.04)
        : _blendArgb(surfaceArgb, 0xFF000000, 0.025);
    final secondaryBgArgb = useDarkSurface
        ? _blendArgb(surfaceArgb, 0xFFFFFFFF, 0.07)
        : 0xFFFFFFFF;
    final metricBgArgb = useDarkSurface
        ? _blendArgb(surfaceArgb, accentArgb, 0.10)
        : _blendArgb(surfaceArgb, accentArgb, 0.05);

    final radius = (css.borderRadiusPx ?? 10.0).clamp(4.0, 14.0);

    return WebChipCardTheme(
      id: 'css:${css.origin}',
      surface: Color(surfaceArgb),
      headerBg: Color(headerBgArgb),
      footerBg: Color(footerBgArgb),
      border: Color(borderArgb),
      divider: Color(dividerArgb),
      headerText: Color(headerTextArgb),
      headerMuted: Color(headerMutedArgb),
      headerIconColor: headerLum < 0.42 ? Colors.white : Color(accentArgb),
      bodyTitle: Color(bodyTitleArgb),
      bodySubtitle: Color(bodyMutedArgb),
      bodyText: Color(bodyTextArgb),
      bodyMuted: Color(bodyMutedArgb),
      primaryBg: Color(accentArgb),
      primaryFg: Color(primaryFgArgb),
      secondaryBg: Color(secondaryBgArgb),
      secondaryFg: Color(bodyTitleArgb),
      secondaryBorder: Color(borderArgb),
      badgeBg: headerLum < 0.42
          ? Colors.white.withValues(alpha: 0.18)
          : Color(accentArgb).withValues(alpha: useDarkSurface ? 0.22 : 0.12),
      badgeFg: headerLum < 0.42 ? Colors.white : Color(accentArgb),
      metricBg: Color(metricBgArgb),
      metricBorder: Color(dividerArgb),
      metricValueColor: Color(accentArgb),
      metricLabelColor: Color(bodyMutedArgb),
      statusOkFg: useDarkSurface
          ? const Color(0xFF4ADE80)
          : const Color(0xFF15803D),
      statusWarnFg: useDarkSurface
          ? const Color(0xFFFBBF24)
          : const Color(0xFFD97706),
      statusDangerFg: useDarkSurface
          ? const Color(0xFFF87171)
          : const Color(0xFFDC2626),
      statusInfoFg: Color(accentArgb),
      statusNeutralFg: Color(bodyMutedArgb),
      borderRadius: radius,
      buttonRadius: (radius * 0.6).clamp(4.0, 10.0),
      accentShape: useColoredBannerHeader
          ? WebChipCardAccentShape.none
          : WebChipCardAccentShape.topBar,
      accentColors: useColoredBannerHeader
          ? const []
          : <Color>[Color(accentArgb)],
      metricsLayout: css.prefersSerifTitle
          ? WebChipMetricsLayout.editorialStrip
          : WebChipMetricsLayout.pills,
      serifTitle: css.prefersSerifTitle,
      isDarkSurface: useDarkSurface,
    );
  }

  static int _blendArgb(int base, int tint, double t) {
    final br = (base >> 16) & 0xFF;
    final bg = (base >> 8) & 0xFF;
    final bb = base & 0xFF;
    final tr = (tint >> 16) & 0xFF;
    final tg = (tint >> 8) & 0xFF;
    final tb = tint & 0xFF;
    final r = (br + (tr - br) * t).round().clamp(0, 255);
    final g = (bg + (tg - bg) * t).round().clamp(0, 255);
    final b = (bb + (tb - bb) * t).round().clamp(0, 255);
    return (0xFF << 24) | (r << 16) | (g << 8) | b;
  }

  static int _ensureTextContrast(
    int candidate, {
    required int backgroundArgb,
    required int fallback,
    required double minRatio,
  }) {
    final opaque = 0xFF000000 | (candidate & 0x00FFFFFF);
    if (WebChipCssExtractor.contrastRatio(opaque, backgroundArgb) >= minRatio) {
      return opaque;
    }
    return fallback;
  }

  static int _ensureReadableAccent(int raw, {required int onSurfaceArgb}) {
    final opaque = 0xFF000000 | (raw & 0x00FFFFFF);
    if (WebChipCssExtractor.contrastRatio(opaque, onSurfaceArgb) >= 3.2) {
      return opaque;
    }
    final darkBg = WebChipCssExtractor.relativeLuminance(onSurfaceArgb) < 0.3;
    return _blendArgb(opaque, darkBg ? 0xFFFFFFFF : 0xFF000000, 0.38);
  }
}

/// Pluggable contract mapping a website URI/plugin to a site-native
/// [WebChipCardTheme].
abstract base class WebChipSiteThemeProvider {
  const WebChipSiteThemeProvider();

  String get id;
  int get priority => 50;

  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  });
}

/// Priority-ordered registry resolving site-native interactive card styles.
final class WebChipSiteThemeRegistry {
  WebChipSiteThemeRegistry({List<WebChipSiteThemeProvider>? providers}) {
    _providers.addAll(
      providers ??
          const <WebChipSiteThemeProvider>[
            _GitHubCardThemeProvider(),
            _GitLabCardThemeProvider(),
            _PubDevCardThemeProvider(),
            _LinearCardThemeProvider(),
            _NpmCardThemeProvider(),
            _PyPiCardThemeProvider(),
            _CratesCardThemeProvider(),
            _PkgGoDevCardThemeProvider(),
            _HuggingFaceCardThemeProvider(),
            _FigmaCardThemeProvider(),
            _JiraCardThemeProvider(),
            _BitbucketCardThemeProvider(),
            _CodebergCardThemeProvider(),
            _ArxivCardThemeProvider(),
            _WikipediaCardThemeProvider(),
            _HackerNewsCardThemeProvider(),
            _StackOverflowCardThemeProvider(),
            _YouTubeCardThemeProvider(),
            _RedditCardThemeProvider(),
            _XTwitterCardThemeProvider(),
            _NotionCardThemeProvider(),
            _GoogleWorkspaceCardThemeProvider(),
            _DocsAndRfcCardThemeProvider(),
          ],
    );
    _sort();
  }

  static final WebChipSiteThemeRegistry shared = WebChipSiteThemeRegistry();

  final List<WebChipSiteThemeProvider> _providers = [];
  final List<WebChipYamlPlugin> _yamlPlugins = [];
  WebChipYamlHostIndex<WebChipYamlPlugin> _yamlHostIndex =
      WebChipYamlHostIndex<WebChipYamlPlugin>.empty();

  List<WebChipSiteThemeProvider> get providers =>
      List<WebChipSiteThemeProvider>.unmodifiable(_providers);

  List<WebChipYamlPlugin> get yamlPlugins =>
      List<WebChipYamlPlugin>.unmodifiable(_yamlPlugins);

  void register(WebChipSiteThemeProvider provider) {
    _providers.removeWhere((p) => p.id == provider.id);
    _providers.add(provider);
    _sort();
  }

  void unregister(String id) {
    _providers.removeWhere((p) => p.id == id);
  }

  /// Hot-swaps active YAML card style overlays in descending priority order
  /// with an O(1) host/suffix lookup index.
  void syncYamlPlugins(List<WebChipYamlPlugin> plugins) {
    final active = plugins
        .where((p) => p.isActive && p.card.hasOverrides)
        .toList(growable: false)
      ..sort((a, b) {
        final byPrio = b.priority.compareTo(a.priority);
        return byPrio != 0 ? byPrio : a.id.compareTo(b.id);
      });
    _yamlPlugins
      ..clear()
      ..addAll(active);
    _yamlHostIndex = WebChipYamlHostIndex<WebChipYamlPlugin>.build(
      active,
      domainsOf: (p) => p.match.domains,
      priorityOf: (p) => p.priority,
      idOf: (p) => p.id,
    );
  }

  void _sort() {
    _providers.sort((a, b) {
      final byPrio = b.priority.compareTo(a.priority);
      return byPrio != 0 ? byPrio : a.id.compareTo(b.id);
    });
  }

  /// Returns `true` when [uri] (or its resolved built-in [pluginId]) is already
  /// backed by a static built-in, YAML overlay, or registered theme provider,
  /// allowing live services to skip runtime stylesheet downloads.
  bool hasStaticThemeFor(Uri uri, {String? pluginId}) {
    for (final yaml in _yamlHostIndex.candidatesForHost(uri.host)) {
      if (yaml.match.matchUri(uri) != null) return true;
    }
    if (pluginId != null &&
        WebChipCssExtractor.hasStaticBuiltInTheme(uri, presetId: pluginId)) {
      return true;
    }
    final host = _hostOf(uri);
    return _staticKnownHosts.contains(host) ||
        host.startsWith('gitlab.') ||
        host.startsWith('jira.') ||
        host.endsWith('.atlassian.net') ||
        host.endsWith('.wikipedia.org') ||
        host.endsWith('.stackexchange.com') ||
        host.endsWith('.notion.site') ||
        host.endsWith('.flutter.dev') ||
        host.endsWith('.dart.dev');
  }

  static const Set<String> _staticKnownHosts = <String>{
    'github.com',
    'gist.github.com',
    'gitlab.com',
    'bitbucket.org',
    'codeberg.org',
    'huggingface.co',
    'hf.co',
    'pub.dev',
    'npmjs.com',
    'pypi.org',
    'crates.io',
    'docs.rs',
    'pkg.go.dev',
    'developer.mozilla.org',
    'flutter.dev',
    'dart.dev',
    'datatracker.ietf.org',
    'rfc-editor.org',
    'arxiv.org',
    'stackoverflow.com',
    'news.ycombinator.com',
    'x.com',
    'twitter.com',
    'reddit.com',
    'youtube.com',
    'youtu.be',
    'figma.com',
    'linear.app',
    'notion.so',
    'notion.com',
    'docs.google.com',
    'drive.google.com',
  };

  WebChipCardTheme resolve({
    required Uri? uri,
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
    WebChipExtractedCssTokens? extractedCss,
  }) {
    WebChipYamlPlugin? matchedYaml;
    if (uri != null) {
      for (final yaml in _yamlHostIndex.candidatesForHost(uri.host)) {
        if (yaml.match.matchUri(uri) != null) {
          matchedYaml = yaml;
          break;
        }
      }
    }

    final effectiveBasePluginId =
        (matchedYaml?.extendsPreset != null &&
            matchedYaml!.extendsPreset!.toLowerCase() != 'none')
        ? matchedYaml.extendsPreset
        : pluginId;

    WebChipCardTheme? baseTheme;
    if (uri != null) {
      for (final provider in _providers) {
        final matched = provider.resolve(
          uri,
          isDark: isDark,
          appColors: appColors,
          pluginId: effectiveBasePluginId,
          statusLabel: statusLabel,
        );
        if (matched != null) {
          baseTheme = matched;
          break;
        }
      }
    }
    baseTheme ??= (extractedCss != null && extractedCss.hasUsableSignal)
        ? WebChipCardTheme.fromExtractedCss(
            extractedCss,
            appColors: appColors,
            isDark: isDark,
          )
        : WebChipCardTheme.fallback(appColors, isDark: isDark);

    if (matchedYaml != null) {
      return baseTheme.applyYamlOverlay(matchedYaml, isDark: isDark);
    }
    return baseTheme;
  }
}

String _hostOf(Uri uri) =>
    uri.host.trim().toLowerCase().replaceFirst(RegExp(r'^www\.'), '');

// ============================================================================
// Built-in Site-Native Card Theme Providers
// ============================================================================

/// GitHub Primer design language: crisp cool canvas, `#D0D7DE` / `#30363D`
/// borders, 8px radius, Primer green `#1F883D` (or merged purple `#8250DF`)
/// solid status badge & CTA, and native `+add / -del` diff block strip.
final class _GitHubCardThemeProvider extends WebChipSiteThemeProvider {
  const _GitHubCardThemeProvider();

  @override
  String get id => 'github';
  @override
  int get priority => 80;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    final host = _hostOf(uri);
    if (host != 'github.com' && host != 'gist.github.com' && pluginId != 'github') {
      return null;
    }
    final isMerged = statusLabel?.toLowerCase() == 'merged';
    final isClosed = statusLabel?.toLowerCase() == 'closed';
    final primaryGreen = isDark ? const Color(0xFF238636) : const Color(0xFF1F883D);
    final mergedPurple = isDark ? const Color(0xFF8957E5) : const Color(0xFF8250DF);
    final closedRed = isDark ? const Color(0xFFDA3633) : const Color(0xFFCF222E);
    final primary = isMerged
        ? mergedPurple
        : (isClosed ? closedRed : primaryGreen);

    return WebChipCardTheme(
      id: id,
      // Directly reproduced from github.githubassets.com light-*.css & dark-*.css:
      // --bgColor-default, --bgColor-muted, --borderColor-default, --fgColor-default,
      // --fgColor-muted, --bgColor-success-emphasis, --bgColor-done-emphasis
      surface: isDark ? const Color(0xFF0D1117) : const Color(0xFFFFFFFF),
      headerBg: isDark ? const Color(0xFF151B23) : const Color(0xFFF6F8FA),
      footerBg: isDark ? const Color(0xFF151B23) : const Color(0xFFF6F8FA),
      border: isDark ? const Color(0xFF3D444D) : const Color(0xFFD1D9E0),
      divider: isDark ? const Color(0xFF2B3138) : const Color(0xFFD8DEE4),
      headerText: isDark ? const Color(0xFFF0F6FC) : const Color(0xFF1F2328),
      headerMuted: isDark ? const Color(0xFF9198A1) : const Color(0xFF59636E),
      headerIconColor: isDark ? const Color(0xFFF0F6FC) : const Color(0xFF1F2328),
      bodyTitle: isDark ? const Color(0xFFF0F6FC) : const Color(0xFF1F2328),
      bodySubtitle: isDark ? const Color(0xFF9198A1) : const Color(0xFF59636E),
      bodyText: isDark ? const Color(0xFFC9D1D9) : const Color(0xFF424A53),
      bodyMuted: isDark ? const Color(0xFF9198A1) : const Color(0xFF59636E),
      primaryBg: primary,
      primaryFg: Colors.white,
      secondaryBg: isDark ? const Color(0xFF212830) : const Color(0xFFFFFFFF),
      secondaryFg: isDark ? const Color(0xFFF0F6FC) : const Color(0xFF24292F),
      secondaryBorder: isDark ? const Color(0xFF3D444D) : const Color(0xFFD1D9E0),
      badgeBg: isDark ? const Color(0xFF212830) : const Color(0xFFEFF2F5),
      badgeFg: isDark ? const Color(0xFFC9D1D9) : const Color(0xFF24292F),
      metricBg: isDark ? const Color(0xFF151B23) : const Color(0xFFF6F8FA),
      metricBorder: isDark ? const Color(0xFF3D444D) : const Color(0xFFD1D9E0),
      metricValueColor: isDark ? const Color(0xFFF0F6FC) : const Color(0xFF1F2328),
      metricLabelColor: isDark ? const Color(0xFF9198A1) : const Color(0xFF59636E),
      statusOkFg: primaryGreen,
      statusWarnFg: isDark ? const Color(0xFFD29922) : const Color(0xFF9A6700),
      statusDangerFg: closedRed,
      statusInfoFg: mergedPurple,
      statusNeutralFg: isDark ? const Color(0xFF9198A1) : const Color(0xFF59636E),
      solidStatusPill: true,
      borderRadius: 6,
      buttonRadius: 6,
      metricsLayout: WebChipMetricsLayout.githubDiffBar,
      isDarkSurface: isDark,
    );
  }
}

/// GitLab Pajamas design language: signature 3px Tanuki gradient top bar,
/// soft lavender header tint, violet `!MR` badge, Pajamas blue `#1F75CB` CTA,
/// and dedicated branch-transfer + pipeline status indicator bar.
final class _GitLabCardThemeProvider extends WebChipSiteThemeProvider {
  const _GitLabCardThemeProvider();

  @override
  String get id => 'gitlab';
  @override
  int get priority => 80;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    final host = _hostOf(uri);
    if (host != 'gitlab.com' && !host.startsWith('gitlab.') && pluginId != 'gitlab') {
      return null;
    }
    return WebChipCardTheme(
      id: id,
      // Reproduced from gitlab.com application.css & <meta name="theme-color">:
      // Light theme-color #F1F0F6, Dark #232128, --gl-color-brand-charcoal #171321,
      // --gl-color-brand-orange-03p/02p/01p, --gl-color-brand-purple-02p #7759C2,
      // --gl-color-blue-500 #1F73CA, --gl-color-brand-gray-01 #D1D0D3
      surface: isDark ? const Color(0xFF171321) : const Color(0xFFFFFFFF),
      headerBg: isDark ? const Color(0xFF232128) : const Color(0xFFF1F0F6),
      footerBg: isDark ? const Color(0xFF201D2A) : const Color(0xFFF9F8FC),
      border: isDark ? const Color(0xFF45424D) : const Color(0xFFD1D0D3),
      divider: isDark ? const Color(0xFF2B2838) : const Color(0xFFE7E5EF),
      headerText: isDark ? const Color(0xFFECEAF5) : const Color(0xFF171321),
      headerMuted: isDark ? const Color(0xFFA2A1A6) : const Color(0xFF74717A),
      headerIconColor: const Color(0xFFFC6D26),
      bodyTitle: isDark ? const Color(0xFFF3F1FA) : const Color(0xFF171321),
      bodySubtitle: isDark ? const Color(0xFFA2A1A6) : const Color(0xFF74717A),
      bodyText: isDark ? const Color(0xFFD1D0D3) : const Color(0xFF45424D),
      bodyMuted: isDark ? const Color(0xFFA2A1A6) : const Color(0xFF74717A),
      primaryBg: isDark ? const Color(0xFF3F8EDD) : const Color(0xFF1F73CA),
      primaryFg: Colors.white,
      secondaryBg: isDark ? const Color(0xFF2B2838) : const Color(0xFFFFFFFF),
      secondaryFg: isDark ? const Color(0xFFE0DCF0) : const Color(0xFF2B2838),
      secondaryBorder: isDark ? const Color(0xFF45424D) : const Color(0xFFD1D0D3),
      badgeBg: isDark ? const Color(0xFF352854) : const Color(0xFFEFE8FA),
      badgeFg: isDark ? const Color(0xFFA989F5) : const Color(0xFF7759C2),
      metricBg: isDark ? const Color(0xFF232128) : const Color(0xFFF6F4FB),
      metricBorder: isDark ? const Color(0xFF3B3650) : const Color(0xFFE3DDF2),
      metricValueColor: isDark ? const Color(0xFFF3F1FA) : const Color(0xFF171321),
      metricLabelColor: isDark ? const Color(0xFFA2A1A6) : const Color(0xFF74717A),
      statusOkFg: isDark ? const Color(0xFF2DA160) : const Color(0xFF108548),
      statusWarnFg: isDark ? const Color(0xFFFCA326) : const Color(0xFFAB6100),
      statusDangerFg: isDark ? const Color(0xFFEC5941) : const Color(0xFFE24329),
      statusInfoFg: isDark ? const Color(0xFF64A7E9) : const Color(0xFF1F73CA),
      statusNeutralFg: isDark ? const Color(0xFFA2A1A6) : const Color(0xFF74717A),
      borderRadius: 8,
      buttonRadius: 4,
      accentShape: WebChipCardAccentShape.topBar,
      accentColors: const [
        Color(0xFFE24329),
        Color(0xFFFC6D26),
        Color(0xFFFCA326),
      ],
      metricsLayout: WebChipMetricsLayout.gitlabPipelineBar,
      isDarkSurface: isDark,
    );
  }
}

/// pub.dev (Dart / Flutter): signature deep Dart Navy `#1C2834` solid top
/// banner with cyan highlights, crisp white body, Dart Blue `#0175C2` CTA,
/// and pub.dev's iconic 3-column boxed KPI scoreboard.
final class _PubDevCardThemeProvider extends WebChipSiteThemeProvider {
  const _PubDevCardThemeProvider();

  @override
  String get id => 'pub_dev';
  @override
  int get priority => 80;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    final host = _hostOf(uri);
    if (host != 'pub.dev' && pluginId != 'pub_dev') return null;

    return WebChipCardTheme(
      id: id,
      // Directly reproduced from pub.dev/static/.../css/style.css:
      // --pub-site_header_banner-background-color: #1C2834,
      // --pub-site_header_banner-text-color: #F8F9FA,
      // --pub-home_banner-link-color: #31B0FC,
      // --pub-button-primary-background / --pub-home_card_title-text-color: #1967D2,
      // --pub-score_label-text-color: #6D7278
      surface: isDark ? const Color(0xFF132030) : const Color(0xFFFFFFFF),
      headerBg: const Color(0xFF1C2834),
      footerBg: isDark ? const Color(0xFF192636) : const Color(0xFFF5F8FA),
      border: isDark ? const Color(0xFF35404D) : const Color(0xFFCFD8E3),
      divider: isDark ? const Color(0xFF25303D) : const Color(0xFFDDDDDD),
      headerText: const Color(0xFFF8F9FA),
      headerMuted: const Color(0xFFA9B7C6),
      headerIconColor: const Color(0xFF31B0FC),
      bodyTitle: isDark ? const Color(0xFF7AC8FF) : const Color(0xFF1967D2),
      bodySubtitle: isDark ? const Color(0xFF9EB0C2) : const Color(0xFF6D7278),
      bodyText: isDark ? const Color(0xFFD1DCE7) : const Color(0xFF35404D),
      bodyMuted: isDark ? const Color(0xFF8D9399) : const Color(0xFF6D7278),
      primaryBg: const Color(0xFF1967D2),
      primaryFg: Colors.white,
      secondaryBg: isDark ? const Color(0xFF1F3044) : const Color(0xFFFFFFFF),
      secondaryFg: isDark ? const Color(0xFFE0ECF8) : const Color(0xFF1C2834),
      secondaryBorder: isDark ? const Color(0xFF4A5868) : const Color(0xFFC8D6E5),
      badgeBg: const Color(0xFF31B0FC).withValues(alpha: 0.2),
      badgeFg: const Color(0xFF7CE0FF),
      metricBg: isDark ? const Color(0xFF192738) : const Color(0xFFF6F9FC),
      metricBorder: isDark ? const Color(0xFF2C3E52) : const Color(0xFFDCE5EE),
      metricValueColor: isDark ? const Color(0xFF31B0FC) : const Color(0xFF1967D2),
      metricLabelColor: isDark ? const Color(0xFF8D9399) : const Color(0xFF6D7278),
      statusOkFg: isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D),
      statusWarnFg: isDark ? const Color(0xFFFFA500) : const Color(0xFFD97706),
      statusDangerFg: isDark ? const Color(0xFFFF4242) : const Color(0xFFDC2626),
      statusInfoFg: isDark ? const Color(0xFF31B0FC) : const Color(0xFF1967D2),
      statusNeutralFg: isDark ? const Color(0xFFA9B7C6) : const Color(0xFF6D7278),
      borderRadius: 8,
      buttonRadius: 5,
      metricsLayout: WebChipMetricsLayout.packageScoreboard,
      isDarkSurface: isDark,
    );
  }
}

/// Linear precision dark-obsidian aesthetic: iconic deep `#14151A` surface,
/// razor-crisp `#2A2C38` hairline border, glowing `#5E6AD2` indigo primary
/// CTA, and compact dark property chips — intentionally dark-native to capture
/// Linear's real UI identity and eliminate light-card fatigue.
final class _LinearCardThemeProvider extends WebChipSiteThemeProvider {
  const _LinearCardThemeProvider();

  @override
  String get id => 'linear';
  @override
  int get priority => 80;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    if (_hostOf(uri) != 'linear.app' && pluginId != 'linear') return null;

    // Directly reproduced from static.linear.app production CSS:
    // --color-bg-primary: #08090a, --color-bg-panel: #0f1011,
    // --color-bg-secondary: #1c1c1f, --color-bg-tertiary: #232326,
    // --color-border-primary: #23252a, --color-border-secondary: #34343a,
    // --color-text-primary: #f7f8f8, --color-text-secondary: #d0d6e0,
    // --color-text-tertiary: #8a8f98, --color-link-primary: #828fff,
    // --color-brand-bg: #5e6ad2, --color-green: #27a644, --color-yellow: #f0bf00
    return const WebChipCardTheme(
      id: 'linear',
      surface: Color(0xFF0F1011),
      headerBg: Color(0xFF161718),
      footerBg: Color(0xFF08090A),
      border: Color(0xFF23252A),
      divider: Color(0xFF23252A),
      headerText: Color(0xFFF7F8F8),
      headerMuted: Color(0xFF8A8F98),
      headerIconColor: Color(0xFF828FFF),
      bodyTitle: Color(0xFFF7F8F8),
      bodySubtitle: Color(0xFF8A8F98),
      bodyText: Color(0xFFD0D6E0),
      bodyMuted: Color(0xFF62666D),
      primaryBg: Color(0xFF5E6AD2),
      primaryFg: Colors.white,
      secondaryBg: Color(0xFF1C1C1F),
      secondaryFg: Color(0xFFD0D6E0),
      secondaryBorder: Color(0xFF34343A),
      badgeBg: Color(0xFF232326),
      badgeFg: Color(0xFF828FFF),
      metricBg: Color(0xFF1C1C1F),
      metricBorder: Color(0xFF28282C),
      metricValueColor: Color(0xFFF7F8F8),
      metricLabelColor: Color(0xFF8A8F98),
      statusOkFg: Color(0xFF27A644),
      statusWarnFg: Color(0xFFF0BF00),
      statusDangerFg: Color(0xFFEB5757),
      statusInfoFg: Color(0xFF828FFF),
      statusNeutralFg: Color(0xFF8A8F98),
      borderRadius: 10,
      buttonRadius: 6,
      metricsLayout: WebChipMetricsLayout.pills,
      isDarkSurface: true,
    );
  }
}

/// npm: stark high-contrast card with signature 3px npm crimson `#CB3837` top
/// ribbon, crisp sharp `6px` corners, and boxed package stats.
final class _NpmCardThemeProvider extends WebChipSiteThemeProvider {
  const _NpmCardThemeProvider();

  @override
  String get id => 'npm';
  @override
  int get priority => 78;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    if (_hostOf(uri) != 'npmjs.com' && pluginId != 'npm') return null;

    return WebChipCardTheme(
      id: id,
      surface: isDark ? const Color(0xFF161618) : const Color(0xFFFFFFFF),
      headerBg: isDark ? const Color(0xFF1E1E21) : const Color(0xFFFAFAFA),
      footerBg: isDark ? const Color(0xFF1B1B1E) : const Color(0xFFF7F7F7),
      border: isDark ? const Color(0xFF35353A) : const Color(0xFFDADADA),
      divider: isDark ? const Color(0xFF2B2B30) : const Color(0xFFEBEBEB),
      headerText: isDark ? const Color(0xFFF4F4F5) : const Color(0xFF222222),
      headerMuted: isDark ? const Color(0xFFA1A1AA) : const Color(0xFF666666),
      headerIconColor: const Color(0xFFCB3837),
      bodyTitle: isDark ? const Color(0xFFFAFAFA) : const Color(0xFF111111),
      bodySubtitle: isDark ? const Color(0xFFA1A1AA) : const Color(0xFF555555),
      bodyText: isDark ? const Color(0xFFD4D4D8) : const Color(0xFF333333),
      bodyMuted: isDark ? const Color(0xFF8E8E98) : const Color(0xFF666666),
      primaryBg: const Color(0xFFCB3837),
      primaryFg: Colors.white,
      secondaryBg: isDark ? const Color(0xFF252529) : const Color(0xFFFFFFFF),
      secondaryFg: isDark ? const Color(0xFFE4E4E7) : const Color(0xFF222222),
      secondaryBorder: isDark ? const Color(0xFF3A3A40) : const Color(0xFFD4D4D4),
      badgeBg: const Color(0xFFCB3837).withValues(alpha: 0.14),
      badgeFg: isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C),
      metricBg: isDark ? const Color(0xFF1E1E22) : const Color(0xFFFAFAFA),
      metricBorder: isDark ? const Color(0xFF323238) : const Color(0xFFE5E5E5),
      metricValueColor: isDark ? const Color(0xFFF87171) : const Color(0xFFCB3837),
      metricLabelColor: isDark ? const Color(0xFFA1A1AA) : const Color(0xFF666666),
      statusOkFg: isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D),
      statusWarnFg: const Color(0xFFD97706),
      statusDangerFg: const Color(0xFFCB3837),
      statusInfoFg: const Color(0xFFCB3837),
      statusNeutralFg: isDark ? const Color(0xFFA1A1AA) : const Color(0xFF666666),
      borderRadius: 6,
      buttonRadius: 4,
      accentShape: WebChipCardAccentShape.topBar,
      accentColors: const [Color(0xFFFB8817), Color(0xFFFF4B01), Color(0xFFC12127)],
      metricsLayout: WebChipMetricsLayout.packageScoreboard,
      isDarkSurface: isDark,
    );
  }
}

/// PyPI: authentic `#006DAD` steel-blue top banner with `#FFD43B` Python gold
/// highlights & package scoreboard.
final class _PyPiCardThemeProvider extends WebChipSiteThemeProvider {
  const _PyPiCardThemeProvider();

  @override
  String get id => 'pypi';
  @override
  int get priority => 78;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    if (_hostOf(uri) != 'pypi.org' && pluginId != 'pypi') return null;

    // Directly reproduced from pypi.org styles.css:
    // Light --color-bg: #ffffff, --color-text: #3a424a, --color-border: #dce0e4,
    // --color-btn-bg: #0069d6; Dark --color-bg: #1b1b1f, --color-text: #d1d5db,
    // --color-border: #33363b
    return WebChipCardTheme(
      id: id,
      surface: isDark ? const Color(0xFF1B1B1F) : const Color(0xFFFFFFFF),
      headerBg: const Color(0xFF0069D6),
      footerBg: isDark ? const Color(0xFF222328) : const Color(0xFFF5F7FA),
      border: isDark ? const Color(0xFF33363B) : const Color(0xFFDCE0E4),
      divider: isDark ? const Color(0xFF2B2E33) : const Color(0xFFE6EAEE),
      headerText: Colors.white,
      headerMuted: const Color(0xFFC5E3F6),
      headerIconColor: const Color(0xFFFFD43B),
      bodyTitle: isDark ? const Color(0xFFF0F6FC) : const Color(0xFF20262C),
      bodySubtitle: isDark ? const Color(0xFF9CA3AF) : const Color(0xFF5A6570),
      bodyText: isDark ? const Color(0xFFD1D5DB) : const Color(0xFF3A424A),
      bodyMuted: isDark ? const Color(0xFF8B929E) : const Color(0xFF677483),
      primaryBg: const Color(0xFF0069D6),
      primaryFg: Colors.white,
      secondaryBg: isDark ? const Color(0xFF25262C) : const Color(0xFFFFFFFF),
      secondaryFg: isDark ? const Color(0xFFE2E6EC) : const Color(0xFF0056B3),
      secondaryBorder: isDark ? const Color(0xFF3B3F46) : const Color(0xFFDCE0E4),
      badgeBg: const Color(0xFFFFD43B).withValues(alpha: 0.24),
      badgeFg: const Color(0xFFFFE57F),
      metricBg: isDark ? const Color(0xFF22242A) : const Color(0xFFF6F9FC),
      metricBorder: isDark ? const Color(0xFF33363B) : const Color(0xFFDCE0E4),
      metricValueColor: isDark ? const Color(0xFF60B6EB) : const Color(0xFF0069D6),
      metricLabelColor: isDark ? const Color(0xFF9CA3AF) : const Color(0xFF677483),
      statusOkFg: isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D),
      statusWarnFg: isDark ? const Color(0xFFFFD43B) : const Color(0xFFD97706),
      statusDangerFg: isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626),
      statusInfoFg: isDark ? const Color(0xFF60B6EB) : const Color(0xFF0069D6),
      statusNeutralFg: isDark ? const Color(0xFF9CA3AF) : const Color(0xFF677483),
      borderRadius: 8,
      buttonRadius: 5,
      metricsLayout: WebChipMetricsLayout.packageScoreboard,
      isDarkSurface: isDark,
    );
  }
}

/// crates.io / docs.rs: authentic warm Rust parchment `#F9F7EC`, Cargo forest
/// green `#3B6837` top stripe, burnt rust `#B7410E` accents, scoreboard strip.
final class _CratesCardThemeProvider extends WebChipSiteThemeProvider {
  const _CratesCardThemeProvider();

  @override
  String get id => 'crates';
  @override
  int get priority => 78;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    final host = _hostOf(uri);
    if (host != 'crates.io' && host != 'docs.rs' && pluginId != 'crates_io') {
      return null;
    }

    // Directly reproduced from rust-lang/crates.io svelte/src/lib/css/global.css:
    // --header-bg-color: light-dark(hsl(115, 31%, 20%) [#264323], #141413),
    // --green800: hsl(115, 31%, 31%) [#3B6736], --yellow500: #FFC733,
    // --orange-700: #C2410C, parchment canvas #F9F7EC
    return WebChipCardTheme(
      id: id,
      surface: isDark ? const Color(0xFF1D1C17) : const Color(0xFFF9F7EC),
      headerBg: isDark ? const Color(0xFF141413) : const Color(0xFF264323),
      footerBg: isDark ? const Color(0xFF22211A) : const Color(0xFFF3F0DF),
      border: isDark ? const Color(0xFF3E3B2F) : const Color(0xFFD6CFAF),
      divider: isDark ? const Color(0xFF343127) : const Color(0xFFE3DEC5),
      headerText: const Color(0xFFF9F7EC),
      headerMuted: const Color(0xFFB7C9B5),
      headerIconColor: const Color(0xFFFFC733),
      bodyTitle: isDark ? const Color(0xFFF7F4E8) : const Color(0xFF222018),
      bodySubtitle: isDark ? const Color(0xFFB5AE94) : const Color(0xFF68624D),
      bodyText: isDark ? const Color(0xFFD9D3BD) : const Color(0xFF3E3B2E),
      bodyMuted: isDark ? const Color(0xFF9C957C) : const Color(0xFF746E59),
      primaryBg: isDark ? const Color(0xFF4C8647) : const Color(0xFF3B6736),
      primaryFg: Colors.white,
      secondaryBg: isDark ? const Color(0xFF2A2820) : const Color(0xFFFFFDF4),
      secondaryFg: isDark ? const Color(0xFFE8E2CD) : const Color(0xFF2F2D22),
      secondaryBorder: isDark ? const Color(0xFF454133) : const Color(0xFFD2CBA9),
      badgeBg: const Color(0xFFFFC733).withValues(alpha: 0.2),
      badgeFg: const Color(0xFFFFD86B),
      metricBg: isDark ? const Color(0xFF25241C) : const Color(0xFFFFFDF5),
      metricBorder: isDark ? const Color(0xFF3C392C) : const Color(0xFFDDD6B8),
      metricValueColor: isDark ? const Color(0xFF8FD189) : const Color(0xFF3B6736),
      metricLabelColor: isDark ? const Color(0xFFADA68E) : const Color(0xFF6E6853),
      statusOkFg: isDark ? const Color(0xFF8FD189) : const Color(0xFF3B6736),
      statusWarnFg: const Color(0xFFD97706),
      statusDangerFg: const Color(0xFFC2410C),
      statusInfoFg: isDark ? const Color(0xFFFFC733) : const Color(0xFFC2410C),
      statusNeutralFg: isDark ? const Color(0xFFADA68E) : const Color(0xFF6B6552),
      borderRadius: 6,
      buttonRadius: 5,
      metricsLayout: WebChipMetricsLayout.packageScoreboard,
      isDarkSurface: isDark,
    );
  }
}

/// pkg.go.dev: Go teal `#007D9C` & cyan `#00ADD8` documentation strip.
final class _PkgGoDevCardThemeProvider extends WebChipSiteThemeProvider {
  const _PkgGoDevCardThemeProvider();

  @override
  String get id => 'pkg_go_dev';
  @override
  int get priority => 76;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    if (_hostOf(uri) != 'pkg.go.dev' && pluginId != 'pkg_go_dev') return null;
    // Directly reproduced from pkg.go.dev/static/frontend/frontend.min.css:
    // --turq-dark: #007d9c, --turq-light: #5dc9e2, --gray-1: #202224,
    // --gray-4: #6e7072, --gray-7: #c6c8ca, --gray-10: #f8f8f8, --border-radius: 4px
    return _brandedTopBarTheme(
      id: id,
      isDark: isDark,
      primary: const Color(0xFF007D9C),
      accentColors: const [Color(0xFF5DC9E2), Color(0xFF007D9C)],
      lightHeaderTint: const Color(0xFFF8F8F8),
      darkHeaderTint: const Color(0xFF14242B),
      metricsLayout: WebChipMetricsLayout.packageScoreboard,
      borderRadius: 6,
      buttonRadius: 4,
    );
  }
}

/// Hugging Face: sunny warm ivory `#FFFDF4` canvas, amber-gold `#FFD21E` →
/// `#FF9D00` top bar, and warm amber metric highlights.
final class _HuggingFaceCardThemeProvider extends WebChipSiteThemeProvider {
  const _HuggingFaceCardThemeProvider();

  @override
  String get id => 'huggingface';
  @override
  int get priority => 78;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    final host = _hostOf(uri);
    if (host != 'huggingface.co' && host != 'hf.co' && pluginId != 'huggingface') {
      return null;
    }
    return WebChipCardTheme(
      id: id,
      surface: isDark ? const Color(0xFF1A1812) : const Color(0xFFFFFDF5),
      headerBg: isDark ? const Color(0xFF242016) : const Color(0xFFFFF8DC),
      footerBg: isDark ? const Color(0xFF201D14) : const Color(0xFFFFFAEA),
      border: isDark ? const Color(0xFF423920) : const Color(0xFFEEDB9B),
      divider: isDark ? const Color(0xFF352E1B) : const Color(0xFFF3E6BC),
      headerText: isDark ? const Color(0xFFFEF7DC) : const Color(0xFF2E2408),
      headerMuted: isDark ? const Color(0xFFC2B280) : const Color(0xFF7D6B33),
      headerIconColor: isDark ? const Color(0xFFFFD21E) : const Color(0xFFD98A00),
      bodyTitle: isDark ? const Color(0xFFFFFAEB) : const Color(0xFF1F1A0A),
      bodySubtitle: isDark ? const Color(0xFFC7B887) : const Color(0xFF786631),
      bodyText: isDark ? const Color(0xFFE2D7B5) : const Color(0xFF453B1D),
      bodyMuted: isDark ? const Color(0xFFA8996B) : const Color(0xFF847548),
      primaryBg: isDark ? const Color(0xFFE59500) : const Color(0xFFD97706),
      primaryFg: Colors.white,
      secondaryBg: isDark ? const Color(0xFF292418) : const Color(0xFFFFFFFF),
      secondaryFg: isDark ? const Color(0xFFF5E9C4) : const Color(0xFF3D3110),
      secondaryBorder: isDark ? const Color(0xFF473E23) : const Color(0xFFE7D69D),
      badgeBg: const Color(0xFFFFD21E).withValues(alpha: isDark ? 0.2 : 0.35),
      badgeFg: isDark ? const Color(0xFFFFD94A) : const Color(0xFF8A5400),
      metricBg: isDark ? const Color(0xFF242016) : const Color(0xFFFFFFFF),
      metricBorder: isDark ? const Color(0xFF3D3520) : const Color(0xFFEDD99E),
      metricValueColor: isDark ? const Color(0xFFFFD21E) : const Color(0xFFB45309),
      metricLabelColor: isDark ? const Color(0xFFB8A97C) : const Color(0xFF7D6B33),
      statusOkFg: isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D),
      statusWarnFg: const Color(0xFFD97706),
      statusDangerFg: const Color(0xFFDC2626),
      statusInfoFg: isDark ? const Color(0xFFFFD21E) : const Color(0xFFB45309),
      statusNeutralFg: isDark ? const Color(0xFFC2B280) : const Color(0xFF7D6B33),
      borderRadius: 10,
      buttonRadius: 6,
      accentShape: WebChipCardAccentShape.topBar,
      accentColors: const [Color(0xFFFFD21E), Color(0xFFFF9D00)],
      metricsLayout: WebChipMetricsLayout.packageScoreboard,
      isDarkSurface: isDark,
    );
  }
}

/// Figma studio design card: 4-color signature Figma spectrum top bar
/// (`#F24E1E`, `#A259FF`, `#1ABCFE`, `#0ACF83`), crisp studio canvas, and
/// Figma Blue `#0D99FF` primary CTA.
final class _FigmaCardThemeProvider extends WebChipSiteThemeProvider {
  const _FigmaCardThemeProvider();

  @override
  String get id => 'figma';
  @override
  int get priority => 80;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    if (_hostOf(uri) != 'figma.com' && pluginId != 'figma') return null;

    return WebChipCardTheme(
      id: id,
      surface: isDark ? const Color(0xFF2C2C2C) : const Color(0xFFFFFFFF),
      headerBg: isDark ? const Color(0xFF222222) : const Color(0xFFF7F7F8),
      footerBg: isDark ? const Color(0xFF252525) : const Color(0xFFF7F7F8),
      border: isDark ? const Color(0xFF444444) : const Color(0xFFE2E2E6),
      divider: isDark ? const Color(0xFF3A3A3A) : const Color(0xFFECECF0),
      headerText: isDark ? const Color(0xFFFFFFFF) : const Color(0xFF1E1E1E),
      headerMuted: isDark ? const Color(0xFFB3B3B3) : const Color(0xFF6B6B72),
      headerIconColor: isDark ? const Color(0xFFA259FF) : const Color(0xFF7B3FE4),
      bodyTitle: isDark ? const Color(0xFFFFFFFF) : const Color(0xFF1E1E1E),
      bodySubtitle: isDark ? const Color(0xFFB3B3B3) : const Color(0xFF6B6B72),
      bodyText: isDark ? const Color(0xFFDADADA) : const Color(0xFF44444A),
      bodyMuted: isDark ? const Color(0xFF9E9E9E) : const Color(0xFF7A7A82),
      primaryBg: const Color(0xFF0D99FF),
      primaryFg: Colors.white,
      secondaryBg: isDark ? const Color(0xFF383838) : const Color(0xFFFFFFFF),
      secondaryFg: isDark ? const Color(0xFFF0F0F0) : const Color(0xFF1E1E1E),
      secondaryBorder: isDark ? const Color(0xFF4C4C4C) : const Color(0xFFDCDCE2),
      badgeBg: const Color(0xFFA259FF).withValues(alpha: isDark ? 0.22 : 0.12),
      badgeFg: isDark ? const Color(0xFFC89BFF) : const Color(0xFF7B3FE4),
      metricBg: isDark ? const Color(0xFF353535) : const Color(0xFFF5F5F7),
      metricBorder: isDark ? const Color(0xFF4A4A4A) : const Color(0xFFE5E5EA),
      metricValueColor: isDark ? const Color(0xFFFFFFFF) : const Color(0xFF1E1E1E),
      metricLabelColor: isDark ? const Color(0xFFB3B3B3) : const Color(0xFF6B6B72),
      statusOkFg: const Color(0xFF0ACF83),
      statusWarnFg: const Color(0xFFF24E1E),
      statusDangerFg: const Color(0xFFF24E1E),
      statusInfoFg: const Color(0xFF0D99FF),
      statusNeutralFg: isDark ? const Color(0xFFB3B3B3) : const Color(0xFF6B6B72),
      borderRadius: 12,
      buttonRadius: 8,
      accentShape: WebChipCardAccentShape.topBar,
      accentColors: const [
        Color(0xFFF24E1E),
        Color(0xFFA259FF),
        Color(0xFF1ABCFE),
        Color(0xFF0ACF83),
      ],
      metricsLayout: WebChipMetricsLayout.pills,
      isDarkSurface: isDark,
    );
  }
}

/// Jira Atlassian Design System: 3px `#0052CC` left vertical rail, cool
/// `#F4F5F7` neutral chrome, uppercase bold lozenge status, `#0052CC` CTA.
final class _JiraCardThemeProvider extends WebChipSiteThemeProvider {
  const _JiraCardThemeProvider();

  @override
  String get id => 'jira';
  @override
  int get priority => 78;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    final host = _hostOf(uri);
    if (!host.endsWith('.atlassian.net') &&
        !host.startsWith('jira.') &&
        pluginId != 'jira') {
      return null;
    }
    // Directly reproduced from Atlassian atlaskit-tokens_light.css & dark.css:
    // Light: --ds-surface #FFFFFF, --ds-surface-sunken #F8F8F8, --ds-text #292A2E,
    // --ds-text-subtle #505258, --ds-background-brand-bold #1868DB
    // Dark: --ds-surface #1D2125, --ds-surface-raised #22272B, --ds-text #B6C2CF,
    // --ds-text-subtle #9FADBC, --ds-background-brand-bold #579DFF
    return WebChipCardTheme(
      id: id,
      surface: isDark ? const Color(0xFF1D2125) : const Color(0xFFFFFFFF),
      headerBg: isDark ? const Color(0xFF22272B) : const Color(0xFFF8F8F8),
      footerBg: isDark ? const Color(0xFF161A1D) : const Color(0xFFF8F8F8),
      border: isDark ? const Color(0xFF38414A) : const Color(0xFFDADCE0),
      divider: isDark ? const Color(0xFF2C333A) : const Color(0xFFEBECF0),
      headerText: isDark ? const Color(0xFFB6C2CF) : const Color(0xFF292A2E),
      headerMuted: isDark ? const Color(0xFF9FADBC) : const Color(0xFF505258),
      headerIconColor: isDark ? const Color(0xFF579DFF) : const Color(0xFF1868DB),
      bodyTitle: isDark ? const Color(0xFFDEE4EA) : const Color(0xFF101214),
      bodySubtitle: isDark ? const Color(0xFF9FADBC) : const Color(0xFF505258),
      bodyText: isDark ? const Color(0xFFB6C2CF) : const Color(0xFF292A2E),
      bodyMuted: isDark ? const Color(0xFF738496) : const Color(0xFF6B778C),
      primaryBg: isDark ? const Color(0xFF579DFF) : const Color(0xFF1868DB),
      primaryFg: isDark ? const Color(0xFF1D2125) : Colors.white,
      secondaryBg: isDark ? const Color(0xFF282E33) : const Color(0xFFFFFFFF),
      secondaryFg: isDark ? const Color(0xFFB6C2CF) : const Color(0xFF292A2E),
      secondaryBorder: isDark ? const Color(0xFF38414A) : const Color(0xFFDADCE0),
      badgeBg: isDark ? const Color(0xFF1C2B41) : const Color(0xFFE9F2FF),
      badgeFg: isDark ? const Color(0xFF579DFF) : const Color(0xFF1868DB),
      metricBg: isDark ? const Color(0xFF22272B) : const Color(0xFFF8F8F8),
      metricBorder: isDark ? const Color(0xFF38414A) : const Color(0xFFE4E6EA),
      metricValueColor: isDark ? const Color(0xFFDEE4EA) : const Color(0xFF101214),
      metricLabelColor: isDark ? const Color(0xFF9FADBC) : const Color(0xFF505258),
      statusOkFg: isDark ? const Color(0xFF4BCE97) : const Color(0xFF006644),
      statusWarnFg: isDark ? const Color(0xFFF5CD47) : const Color(0xFF974F0C),
      statusDangerFg: isDark ? const Color(0xFFF87168) : const Color(0xFFAE2E24),
      statusInfoFg: isDark ? const Color(0xFF579DFF) : const Color(0xFF1868DB),
      statusNeutralFg: isDark ? const Color(0xFF9FADBC) : const Color(0xFF505258),
      borderRadius: 6,
      buttonRadius: 4,
      accentShape: WebChipCardAccentShape.leftRail,
      accentColors: const [Color(0xFF1868DB), Color(0xFF579DFF)],
      uppercaseStatus: true,
      isDarkSurface: isDark,
    );
  }
}

final class _BitbucketCardThemeProvider extends WebChipSiteThemeProvider {
  const _BitbucketCardThemeProvider();
  @override
  String get id => 'bitbucket';
  @override
  int get priority => 76;
  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    if (_hostOf(uri) != 'bitbucket.org' && pluginId != 'bitbucket') return null;
    return _brandedTopBarTheme(
      id: id,
      isDark: isDark,
      primary: const Color(0xFF1868DB),
      accentColors: const [Color(0xFF1868DB), Color(0xFF579DFF)],
      lightHeaderTint: const Color(0xFFF8F8F8),
      darkHeaderTint: const Color(0xFF22272B),
      metricsLayout: WebChipMetricsLayout.gitlabPipelineBar,
      borderRadius: 6,
      buttonRadius: 4,
    );
  }
}

final class _CodebergCardThemeProvider extends WebChipSiteThemeProvider {
  const _CodebergCardThemeProvider();
  @override
  String get id => 'codeberg';
  @override
  int get priority => 76;
  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    if (_hostOf(uri) != 'codeberg.org' && pluginId != 'codeberg') return null;
    return _brandedTopBarTheme(
      id: id,
      isDark: isDark,
      primary: const Color(0xFF2185D0),
      accentColors: const [Color(0xFF2185D0), Color(0xFF56B4E9)],
      lightHeaderTint: const Color(0xFFF3F9FE),
      darkHeaderTint: const Color(0xFF152230),
    );
  }
}

/// arXiv: classic academic paper sheet with crimson `#B31B1B` top rule,
/// serif headline typography, and editorial inline metadata.
final class _ArxivCardThemeProvider extends WebChipSiteThemeProvider {
  const _ArxivCardThemeProvider();

  @override
  String get id => 'arxiv';
  @override
  int get priority => 78;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    if (_hostOf(uri) != 'arxiv.org' && pluginId != 'arxiv') return null;
    // Directly reproduced from arxiv.org/static/browse/.../css/arXiv.css:
    // #header { background-color: #b31b1b; color: #fff; border-bottom: 2px solid #ccc; }
    // body { background-color: #fff; color: #000; }
    return WebChipCardTheme(
      id: id,
      surface: isDark ? const Color(0xFF181616) : const Color(0xFFFFFFFF),
      headerBg: const Color(0xFFB31B1B),
      footerBg: isDark ? const Color(0xFF1E1A1A) : const Color(0xFFF9F7F5),
      border: isDark ? const Color(0xFF3E3030) : const Color(0xFFCCCCCC),
      divider: isDark ? const Color(0xFF322828) : const Color(0xFFCCCCCC),
      headerText: Colors.white,
      headerMuted: const Color(0xFFF7D6D6),
      headerIconColor: Colors.white,
      bodyTitle: isDark ? const Color(0xFFFAF5F5) : const Color(0xFF000000),
      bodySubtitle: isDark ? const Color(0xFFB8A1A1) : const Color(0xFF555555),
      bodyText: isDark ? const Color(0xFFDAD0D0) : const Color(0xFF222222),
      bodyMuted: isDark ? const Color(0xFF9C8888) : const Color(0xFF666666),
      primaryBg: const Color(0xFFB31B1B),
      primaryFg: Colors.white,
      secondaryBg: isDark ? const Color(0xFF261F1F) : const Color(0xFFFFFFFF),
      secondaryFg: isDark ? const Color(0xFFEDE4E4) : const Color(0xFF222222),
      secondaryBorder: isDark ? const Color(0xFF423333) : const Color(0xFFCCCCCC),
      badgeBg: Colors.white.withValues(alpha: 0.2),
      badgeFg: Colors.white,
      metricBg: isDark ? const Color(0xFF231D1D) : const Color(0xFFF8F4F1),
      metricBorder: isDark ? const Color(0xFF3C2F2F) : const Color(0xFFDDDDDD),
      metricValueColor: isDark ? const Color(0xFFF28B8B) : const Color(0xFFB31B1B),
      metricLabelColor: isDark ? const Color(0xFFB59E9E) : const Color(0xFF666666),
      statusOkFg: isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D),
      statusWarnFg: isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706),
      statusDangerFg: isDark ? const Color(0xFFF87171) : const Color(0xFFB31B1B),
      statusInfoFg: isDark ? const Color(0xFFF28B8B) : const Color(0xFFB31B1B),
      statusNeutralFg: isDark ? const Color(0xFFB59E9E) : const Color(0xFF666666),
      borderRadius: 6,
      buttonRadius: 4,
      metricsLayout: WebChipMetricsLayout.editorialStrip,
      serifTitle: true,
      isDarkSurface: isDark,
    );
  }
}

/// Wikipedia: classic encyclopedia white paper with `#A2A9B1` border, serif
/// article title with a bottom hairline rule, and Wikipedia blue `#3366CC` CTA.
final class _WikipediaCardThemeProvider extends WebChipSiteThemeProvider {
  const _WikipediaCardThemeProvider();

  @override
  String get id => 'wikipedia';
  @override
  int get priority => 78;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    if (!_hostOf(uri).endsWith('.wikipedia.org') && pluginId != 'wikipedia') {
      return null;
    }
    return WebChipCardTheme(
      id: id,
      surface: isDark ? const Color(0xFF151719) : const Color(0xFFFFFFFF),
      headerBg: isDark ? const Color(0xFF1C1F22) : const Color(0xFFF8F9FA),
      footerBg: isDark ? const Color(0xFF1B1E21) : const Color(0xFFF8F9FA),
      border: isDark ? const Color(0xFF3A4047) : const Color(0xFFA2A9B1),
      divider: isDark ? const Color(0xFF2D3238) : const Color(0xFFEAECF0),
      headerText: isDark ? const Color(0xFFEAECEF) : const Color(0xFF202122),
      headerMuted: isDark ? const Color(0xFF9AA1A9) : const Color(0xFF54595D),
      headerIconColor: isDark ? const Color(0xFFEAECEF) : const Color(0xFF202122),
      bodyTitle: isDark ? const Color(0xFFF5F7F9) : const Color(0xFF000000),
      bodySubtitle: isDark ? const Color(0xFF9AA1A9) : const Color(0xFF54595D),
      bodyText: isDark ? const Color(0xFFCFD4DA) : const Color(0xFF202122),
      bodyMuted: isDark ? const Color(0xFF8C939B) : const Color(0xFF72777D),
      primaryBg: isDark ? const Color(0xFF6B9EFF) : const Color(0xFF3366CC),
      primaryFg: isDark ? const Color(0xFF101418) : Colors.white,
      secondaryBg: isDark ? const Color(0xFF22262A) : const Color(0xFFFFFFFF),
      secondaryFg: isDark ? const Color(0xFFE0E4E8) : const Color(0xFF202122),
      secondaryBorder: isDark ? const Color(0xFF3A4047) : const Color(0xFFA2A9B1),
      badgeBg: isDark ? const Color(0xFF252A30) : const Color(0xFFEAECF0),
      badgeFg: isDark ? const Color(0xFFD0D5DC) : const Color(0xFF54595D),
      metricBg: isDark ? const Color(0xFF1E2226) : const Color(0xFFF8F9FA),
      metricBorder: isDark ? const Color(0xFF32383F) : const Color(0xFFEAECF0),
      metricValueColor: isDark ? const Color(0xFFEAECEF) : const Color(0xFF202122),
      metricLabelColor: isDark ? const Color(0xFF9AA1A9) : const Color(0xFF54595D),
      statusOkFg: isDark ? const Color(0xFF6B9EFF) : const Color(0xFF3366CC),
      statusWarnFg: const Color(0xFFD97706),
      statusDangerFg: const Color(0xFFDC2626),
      statusInfoFg: isDark ? const Color(0xFF6B9EFF) : const Color(0xFF3366CC),
      statusNeutralFg: isDark ? const Color(0xFF9AA1A9) : const Color(0xFF54595D),
      borderRadius: 4,
      buttonRadius: 4,
      metricsLayout: WebChipMetricsLayout.editorialStrip,
      serifTitle: true,
      titleBottomRule: true,
      isDarkSurface: isDark,
    );
  }
}

/// Hacker News: authentic `#F6F6EF` warm newsprint canvas with solid `#FF6600`
/// YC Orange top banner and crisp tabular editorial metrics.
final class _HackerNewsCardThemeProvider extends WebChipSiteThemeProvider {
  const _HackerNewsCardThemeProvider();

  @override
  String get id => 'hackernews';
  @override
  int get priority => 78;

  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    if (_hostOf(uri) != 'news.ycombinator.com' && pluginId != 'hackernews') {
      return null;
    }
    // Directly reproduced from news.ycombinator.com/news.css:
    // #F6F6EF newsprint canvas, #FF6600 top bar with #222222 .pagetop bold ink,
    // #828282 subtext metadata
    return WebChipCardTheme(
      id: id,
      surface: isDark ? const Color(0xFF1B1916) : const Color(0xFFF6F6EF),
      headerBg: const Color(0xFFFF6600),
      footerBg: isDark ? const Color(0xFF211E1A) : const Color(0xFFECECE2),
      border: isDark ? const Color(0xFF3E352B) : const Color(0xFFD7D7C8),
      divider: isDark ? const Color(0xFF302A22) : const Color(0xFFE0E0D2),
      headerText: const Color(0xFF111111),
      headerMuted: const Color(0xFF3B1900),
      headerIconColor: const Color(0xFF111111),
      bodyTitle: isDark ? const Color(0xFFF5F3EC) : const Color(0xFF000000),
      bodySubtitle: isDark ? const Color(0xFFB3A99A) : const Color(0xFF828282),
      bodyText: isDark ? const Color(0xFFD9D4CA) : const Color(0xFF222222),
      bodyMuted: isDark ? const Color(0xFF9E9689) : const Color(0xFF828282),
      primaryBg: const Color(0xFFFF6600),
      primaryFg: const Color(0xFF111111),
      secondaryBg: isDark ? const Color(0xFF28241E) : const Color(0xFFFFFEF9),
      secondaryFg: isDark ? const Color(0xFFEBE5DA) : const Color(0xFF222222),
      secondaryBorder: isDark ? const Color(0xFF423A30) : const Color(0xFFD2D2C4),
      badgeBg: Colors.black.withValues(alpha: 0.14),
      badgeFg: const Color(0xFF111111),
      metricBg: isDark ? const Color(0xFF24201B) : const Color(0xFFEFEEE4),
      metricBorder: isDark ? const Color(0xFF3B332A) : const Color(0xFFDADACC),
      metricValueColor: isDark ? const Color(0xFFFF8838) : const Color(0xFFD95300),
      metricLabelColor: isDark ? const Color(0xFFB3A99A) : const Color(0xFF828282),
      statusOkFg: isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D),
      statusWarnFg: isDark ? const Color(0xFFFF8838) : const Color(0xFFD95300),
      statusDangerFg: isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626),
      statusInfoFg: isDark ? const Color(0xFFFF8838) : const Color(0xFFD95300),
      statusNeutralFg: isDark ? const Color(0xFFB3A99A) : const Color(0xFF828282),
      borderRadius: 4,
      buttonRadius: 4,
      metricsLayout: WebChipMetricsLayout.editorialStrip,
      isDarkSurface: isDark,
    );
  }
}

/// Stack Overflow / Stack Exchange: crisp `#F48024` orange left rail & green
/// answered accent.
final class _StackOverflowCardThemeProvider extends WebChipSiteThemeProvider {
  const _StackOverflowCardThemeProvider();
  @override
  String get id => 'stackoverflow';
  @override
  int get priority => 76;
  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    final host = _hostOf(uri);
    if (host != 'stackoverflow.com' &&
        !host.endsWith('.stackexchange.com') &&
        pluginId != 'stackexchange') {
      return null;
    }
    // Directly reproduced from @stackoverflow/stacks dist/css/stacks.min.css:
    // Light: --white #fff, --black-100 #f7f6f5, --black-200 #dee0e3,
    // --black-600 #211d1e, --orange-400 #e86113, --green-500 #4d730b
    // Dark: --white #141414, --black-100 #262626, --black-200 #575757,
    // --orange-400 #e6ab8a, --green-500 #cce6a1
    return WebChipCardTheme(
      id: id,
      surface: isDark ? const Color(0xFF141414) : const Color(0xFFFFFFFF),
      headerBg: isDark ? const Color(0xFF262626) : const Color(0xFFF7F6F5),
      footerBg: isDark ? const Color(0xFF1E1E1E) : const Color(0xFFF7F6F5),
      border: isDark ? const Color(0xFF575757) : const Color(0xFFDEE0E3),
      divider: isDark ? const Color(0xFF333333) : const Color(0xFFECEAE8),
      headerText: isDark ? const Color(0xFFFFFFFF) : const Color(0xFF211D1E),
      headerMuted: isDark ? const Color(0xFFB5B5B5) : const Color(0xFF6A737C),
      headerIconColor: isDark ? const Color(0xFFE6AB8A) : const Color(0xFFE86113),
      bodyTitle: isDark ? const Color(0xFFFFFFFF) : const Color(0xFF211D1E),
      bodySubtitle: isDark ? const Color(0xFFB5B5B5) : const Color(0xFF6A737C),
      bodyText: isDark ? const Color(0xFFD9D9D9) : const Color(0xFF3B4045),
      bodyMuted: isDark ? const Color(0xFF9E9E9E) : const Color(0xFF7B848C),
      primaryBg: const Color(0xFFE86113),
      primaryFg: Colors.white,
      secondaryBg: isDark ? const Color(0xFF262626) : const Color(0xFFFFFFFF),
      secondaryFg: isDark ? const Color(0xFFF0F0F0) : const Color(0xFF211D1E),
      secondaryBorder: isDark ? const Color(0xFF575757) : const Color(0xFFDEE0E3),
      badgeBg: const Color(0xFFE86113).withValues(alpha: 0.14),
      badgeFg: isDark ? const Color(0xFFE6AB8A) : const Color(0xFFBF4904),
      metricBg: isDark ? const Color(0xFF262626) : const Color(0xFFF7F6F5),
      metricBorder: isDark ? const Color(0xFF424242) : const Color(0xFFDEE0E3),
      metricValueColor: isDark ? const Color(0xFFCCE6A1) : const Color(0xFF4D730B),
      metricLabelColor: isDark ? const Color(0xFFB5B5B5) : const Color(0xFF6A737C),
      statusOkFg: isDark ? const Color(0xFFCCE6A1) : const Color(0xFF4D730B),
      statusWarnFg: const Color(0xFFE86113),
      statusDangerFg: const Color(0xFFDC2626),
      statusInfoFg: isDark ? const Color(0xFFCCDDFF) : const Color(0xFF2445B3),
      statusNeutralFg: isDark ? const Color(0xFFB5B5B5) : const Color(0xFF6A737C),
      borderRadius: 6,
      buttonRadius: 5,
      accentShape: WebChipCardAccentShape.leftRail,
      accentColors: const [Color(0xFFE86113)],
      isDarkSurface: isDark,
    );
  }
}

final class _YouTubeCardThemeProvider extends WebChipSiteThemeProvider {
  const _YouTubeCardThemeProvider();
  @override
  String get id => 'youtube';
  @override
  int get priority => 76;
  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    final host = _hostOf(uri);
    if (host != 'youtube.com' && host != 'youtu.be' && pluginId != 'youtube') {
      return null;
    }
    return _brandedTopBarTheme(
      id: id,
      isDark: isDark,
      primary: const Color(0xFFCC0000),
      accentColors: const [Color(0xFFFF0000)],
      lightHeaderTint: const Color(0xFFFFF7F7),
      darkHeaderTint: const Color(0xFF1F1212),
      borderRadius: 12,
      buttonRadius: 16,
    );
  }
}

final class _RedditCardThemeProvider extends WebChipSiteThemeProvider {
  const _RedditCardThemeProvider();
  @override
  String get id => 'reddit';
  @override
  int get priority => 74;
  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    if (_hostOf(uri) != 'reddit.com' && pluginId != 'reddit') return null;
    return _brandedTopBarTheme(
      id: id,
      isDark: isDark,
      primary: const Color(0xFFFF4500),
      accentColors: const [Color(0xFFFF4500)],
      lightHeaderTint: const Color(0xFFFFF8F5),
      darkHeaderTint: const Color(0xFF211612),
      borderRadius: 12,
      buttonRadius: 16,
    );
  }
}

final class _XTwitterCardThemeProvider extends WebChipSiteThemeProvider {
  const _XTwitterCardThemeProvider();
  @override
  String get id => 'x';
  @override
  int get priority => 74;
  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    final host = _hostOf(uri);
    if (host != 'x.com' && host != 'twitter.com' && pluginId != 'x_twitter') {
      return null;
    }
    return WebChipCardTheme(
      id: id,
      surface: isDark ? const Color(0xFF000000) : const Color(0xFFFFFFFF),
      headerBg: isDark ? const Color(0xFF0B0E11) : const Color(0xFFF7F9F9),
      footerBg: isDark ? const Color(0xFF0B0E11) : const Color(0xFFF7F9F9),
      border: isDark ? const Color(0xFF2F3336) : const Color(0xFFEFF3F4),
      divider: isDark ? const Color(0xFF2F3336) : const Color(0xFFEFF3F4),
      headerText: isDark ? const Color(0xFFE7E9EA) : const Color(0xFF0F1419),
      headerMuted: const Color(0xFF71767B),
      headerIconColor: isDark ? const Color(0xFFE7E9EA) : const Color(0xFF0F1419),
      bodyTitle: isDark ? const Color(0xFFE7E9EA) : const Color(0xFF0F1419),
      bodySubtitle: const Color(0xFF71767B),
      bodyText: isDark ? const Color(0xFFD6D9DB) : const Color(0xFF272C30),
      bodyMuted: const Color(0xFF71767B),
      primaryBg: isDark ? const Color(0xFFEFF3F4) : const Color(0xFF0F1419),
      primaryFg: isDark ? const Color(0xFF0F1419) : Colors.white,
      secondaryBg: isDark ? const Color(0xFF16181C) : const Color(0xFFFFFFFF),
      secondaryFg: isDark ? const Color(0xFFE7E9EA) : const Color(0xFF0F1419),
      secondaryBorder: isDark ? const Color(0xFF333639) : const Color(0xFFCFD9DE),
      badgeBg: isDark ? const Color(0xFF1D1F23) : const Color(0xFFEFF3F4),
      badgeFg: isDark ? const Color(0xFFE7E9EA) : const Color(0xFF0F1419),
      metricBg: isDark ? const Color(0xFF16181C) : const Color(0xFFF7F9F9),
      metricBorder: isDark ? const Color(0xFF2F3336) : const Color(0xFFEFF3F4),
      metricValueColor: isDark ? const Color(0xFFE7E9EA) : const Color(0xFF0F1419),
      metricLabelColor: const Color(0xFF71767B),
      statusOkFg: const Color(0xFF00BA7C),
      statusWarnFg: const Color(0xFFFFAD1F),
      statusDangerFg: const Color(0xFFF91880),
      statusInfoFg: const Color(0xFF1D9BF0),
      statusNeutralFg: const Color(0xFF71767B),
      borderRadius: 14,
      buttonRadius: 16,
      isDarkSurface: isDark,
    );
  }
}

final class _NotionCardThemeProvider extends WebChipSiteThemeProvider {
  const _NotionCardThemeProvider();
  @override
  String get id => 'notion';
  @override
  int get priority => 74;
  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    final host = _hostOf(uri);
    if (host != 'notion.so' &&
        host != 'notion.com' &&
        !host.endsWith('.notion.site') &&
        pluginId != 'notion') {
      return null;
    }
    // Reproduced from notion.com CSS: --text-color-regular #040404,
    // --text-color-dark #111, --tatami-border-radius-500 8px
    return WebChipCardTheme(
      id: id,
      surface: isDark ? const Color(0xFF191919) : const Color(0xFFFFFFFF),
      headerBg: isDark ? const Color(0xFF202020) : const Color(0xFFFBFBFA),
      footerBg: isDark ? const Color(0xFF202020) : const Color(0xFFF7F6F3),
      border: isDark ? const Color(0xFF333333) : const Color(0xFFE6E6E6),
      divider: isDark ? const Color(0xFF2B2B2B) : const Color(0xFFECEBE7),
      headerText: isDark ? const Color(0xFFEBEBEB) : const Color(0xFF111111),
      headerMuted: isDark ? const Color(0xFF9B9B9B) : const Color(0xFF787774),
      headerIconColor: isDark ? const Color(0xFFEBEBEB) : const Color(0xFF111111),
      bodyTitle: isDark ? const Color(0xFFF2F2F2) : const Color(0xFF040404),
      bodySubtitle: isDark ? const Color(0xFF9B9B9B) : const Color(0xFF787774),
      bodyText: isDark ? const Color(0xFFD0D0D0) : const Color(0xFF37352F),
      bodyMuted: isDark ? const Color(0xFF8C8C8C) : const Color(0xFF91908C),
      primaryBg: isDark ? const Color(0xFFEBEBEB) : const Color(0xFF111111),
      primaryFg: isDark ? const Color(0xFF191919) : Colors.white,
      secondaryBg: isDark ? const Color(0xFF262626) : const Color(0xFFFFFFFF),
      secondaryFg: isDark ? const Color(0xFFE0E0E0) : const Color(0xFF111111),
      secondaryBorder: isDark ? const Color(0xFF383838) : const Color(0xFFE0DFDB),
      badgeBg: isDark ? const Color(0xFF2B2B2B) : const Color(0xFFF1F0EC),
      badgeFg: isDark ? const Color(0xFFD0D0D0) : const Color(0xFF5A5852),
      metricBg: isDark ? const Color(0xFF242424) : const Color(0xFFF7F6F3),
      metricBorder: isDark ? const Color(0xFF343434) : const Color(0xFFE6E5E0),
      metricValueColor: isDark ? const Color(0xFFEBEBEB) : const Color(0xFF111111),
      metricLabelColor: isDark ? const Color(0xFF9B9B9B) : const Color(0xFF787774),
      statusOkFg: const Color(0xFF0F7B6C),
      statusWarnFg: const Color(0xFFD9730D),
      statusDangerFg: const Color(0xFFE03E3E),
      statusInfoFg: const Color(0xFF0B6E99),
      statusNeutralFg: isDark ? const Color(0xFF9B9B9B) : const Color(0xFF787774),
      borderRadius: 8,
      buttonRadius: 5,
      accentShape: WebChipCardAccentShape.leftRail,
      accentColors: isDark
          ? const [Color(0xFF5A5A5A)]
          : const [Color(0xFF111111)],
      isDarkSurface: isDark,
    );
  }
}

final class _GoogleWorkspaceCardThemeProvider extends WebChipSiteThemeProvider {
  const _GoogleWorkspaceCardThemeProvider();
  @override
  String get id => 'google_workspace';
  @override
  int get priority => 74;
  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    final host = _hostOf(uri);
    if (host != 'docs.google.com' &&
        host != 'drive.google.com' &&
        pluginId != 'google_workspace') {
      return null;
    }
    final path = uri.path.toLowerCase();
    final Color primary;
    final Color tint;
    if (path.startsWith('/spreadsheets')) {
      primary = const Color(0xFF0F9D58);
      tint = const Color(0xFFF2FBF6);
    } else if (path.startsWith('/presentation')) {
      primary = const Color(0xFFD97706);
      tint = const Color(0xFFFFFAF0);
    } else {
      // Reproduced from workspace.google.com Material 3 primary #0B57D0 & #F1F4F8
      primary = const Color(0xFF0B57D0);
      tint = const Color(0xFFF1F4F8);
    }
    return _brandedTopBarTheme(
      id: id,
      isDark: isDark,
      primary: primary,
      accentColors: [primary],
      lightHeaderTint: tint,
      darkHeaderTint: const Color(0xFF1C2128),
      borderRadius: 12,
      buttonRadius: 16,
    );
  }
}

final class _DocsAndRfcCardThemeProvider extends WebChipSiteThemeProvider {
  const _DocsAndRfcCardThemeProvider();
  @override
  String get id => 'docs_rfc';
  @override
  int get priority => 70;
  @override
  WebChipCardTheme? resolve(
    Uri uri, {
    required bool isDark,
    required PolyglotColors appColors,
    String? pluginId,
    String? statusLabel,
  }) {
    final host = _hostOf(uri);
    if (host == 'developer.mozilla.org' || pluginId == 'mdn') {
      // Reproduced from developer.mozilla.org styles-global.css:
      // --color-gray-90 #f7f7f8, --color-gray-10 #212426, --color-blue-50 #0a5dbd
      return _brandedTopBarTheme(
        id: 'mdn',
        isDark: isDark,
        primary: isDark ? const Color(0xFF8CB4FF) : const Color(0xFF0A5DBD),
        primaryFg: isDark ? const Color(0xFF121212) : Colors.white,
        accentColors: const [Color(0xFF212426), Color(0xFF0A5DBD)],
        lightHeaderTint: const Color(0xFFF7F7F8),
        darkHeaderTint: const Color(0xFF212426),
        borderRadius: 4,
        buttonRadius: 4,
      );
    }
    if (host.endsWith('flutter.dev') ||
        host.endsWith('dart.dev') ||
        pluginId == 'flutter_dart_docs') {
      // Reproduced from docs.flutter.dev/assets/css/main.css:
      // --site-primary-color #0468D7, --site-accent-color #833ef2,
      // --site-inset-bgColor #F6F7F8, --site-radius 0.35rem (~6px)
      return _brandedTopBarTheme(
        id: 'flutter',
        isDark: isDark,
        primary: const Color(0xFF0468D7),
        accentColors: const [Color(0xFF0468D7), Color(0xFF833EF2)],
        lightHeaderTint: const Color(0xFFF6F7F8),
        darkHeaderTint: const Color(0xFF132030),
        borderRadius: 6,
        buttonRadius: 6,
      );
    }
    if (host == 'datatracker.ietf.org' ||
        host == 'rfc-editor.org' ||
        pluginId == 'rfc_ietf') {
      // Reproduced from datatracker.ietf.org: monochrome spec card + mono title
      return WebChipCardTheme(
        id: 'rfc',
        surface: isDark ? const Color(0xFF16191E) : const Color(0xFFFFFFFF),
        headerBg: isDark ? const Color(0xFF1E242D) : const Color(0xFFF5F7FA),
        footerBg: isDark ? const Color(0xFF1B2028) : const Color(0xFFF8F9FB),
        border: isDark ? const Color(0xFF313946) : const Color(0xFFCBD5E1),
        divider: isDark ? const Color(0xFF282F3A) : const Color(0xFFE2E8F0),
        headerText: isDark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A),
        headerMuted: isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
        headerIconColor: isDark ? const Color(0xFF94A3B8) : const Color(0xFF334155),
        bodyTitle: isDark ? const Color(0xFFF8FAFC) : const Color(0xFF0F172A),
        bodySubtitle: isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
        bodyText: isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155),
        bodyMuted: isDark ? const Color(0xFF8291A5) : const Color(0xFF64748B),
        primaryBg: const Color(0xFF334155),
        primaryFg: Colors.white,
        secondaryBg: isDark ? const Color(0xFF222933) : const Color(0xFFFFFFFF),
        secondaryFg: isDark ? const Color(0xFFE2E8F0) : const Color(0xFF1E293B),
        secondaryBorder: isDark ? const Color(0xFF384252) : const Color(0xFFCBD5E1),
        badgeBg: const Color(0xFF334155).withValues(alpha: isDark ? 0.35 : 0.12),
        badgeFg: isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155),
        metricBg: isDark ? const Color(0xFF1E242D) : const Color(0xFFF8FAFC),
        metricBorder: isDark ? const Color(0xFF313946) : const Color(0xFFE2E8F0),
        metricValueColor: isDark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A),
        metricLabelColor: isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
        statusOkFg: isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D),
        statusWarnFg: const Color(0xFFD97706),
        statusDangerFg: const Color(0xFFDC2626),
        statusInfoFg: isDark ? const Color(0xFF94A3B8) : const Color(0xFF334155),
        statusNeutralFg: isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
        borderRadius: 4,
        buttonRadius: 4,
        accentShape: WebChipCardAccentShape.topBar,
        accentColors: const [Color(0xFF334155)],
        metricsLayout: WebChipMetricsLayout.editorialStrip,
        monoTitle: true,
        isDarkSurface: isDark,
      );
    }
    return null;
  }
}

WebChipCardTheme _brandedTopBarTheme({
  required String id,
  required bool isDark,
  required Color primary,
  Color primaryFg = Colors.white,
  required List<Color> accentColors,
  required Color lightHeaderTint,
  required Color darkHeaderTint,
  WebChipMetricsLayout metricsLayout = WebChipMetricsLayout.pills,
  double borderRadius = 10,
  double buttonRadius = 6,
}) {
  return WebChipCardTheme(
    id: id,
    surface: isDark ? const Color(0xFF16181D) : const Color(0xFFFFFFFF),
    headerBg: isDark ? darkHeaderTint : lightHeaderTint,
    footerBg: isDark ? const Color(0xFF1C1F26) : const Color(0xFFF8F9FB),
    border: isDark ? const Color(0xFF2F3440) : const Color(0xFFD8DEE6),
    divider: isDark ? const Color(0xFF262A34) : const Color(0xFFE8ECF1),
    headerText: isDark ? const Color(0xFFECEFF4) : const Color(0xFF1E232A),
    headerMuted: isDark ? const Color(0xFF949CA9) : const Color(0xFF5E6774),
    headerIconColor: primary,
    bodyTitle: isDark ? const Color(0xFFF3F5F8) : const Color(0xFF15191F),
    bodySubtitle: isDark ? const Color(0xFF949CA9) : const Color(0xFF5A6370),
    bodyText: isDark ? const Color(0xFFCBD2DC) : const Color(0xFF3B434F),
    bodyMuted: isDark ? const Color(0xFF838C99) : const Color(0xFF6B7482),
    primaryBg: primary,
    primaryFg: primaryFg,
    secondaryBg: isDark ? const Color(0xFF222630) : const Color(0xFFFFFFFF),
    secondaryFg: isDark ? const Color(0xFFDFE4EC) : const Color(0xFF252B33),
    secondaryBorder: isDark ? const Color(0xFF353B49) : const Color(0xFFD4DBE3),
    badgeBg: primary.withValues(alpha: isDark ? 0.22 : 0.12),
    badgeFg: primary,
    metricBg: isDark ? const Color(0xFF1E222B) : const Color(0xFFF5F7FA),
    metricBorder: isDark ? const Color(0xFF303644) : const Color(0xFFE2E7EE),
    metricValueColor: primary,
    metricLabelColor: isDark ? const Color(0xFF949CA9) : const Color(0xFF5E6774),
    statusOkFg: isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D),
    statusWarnFg: isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706),
    statusDangerFg: isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626),
    statusInfoFg: primary,
    statusNeutralFg: isDark ? const Color(0xFF949CA9) : const Color(0xFF5E6774),
    borderRadius: borderRadius,
    buttonRadius: buttonRadius,
    accentShape: WebChipCardAccentShape.topBar,
    accentColors: accentColors,
    metricsLayout: metricsLayout,
    isDarkSurface: isDark,
  );
}
