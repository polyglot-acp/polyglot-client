import 'package:material_ui/material_ui.dart';

import '../design/polyglot_theme.dart';
import '../design/primitives.dart';
import 'polyglot_tool_models.dart';

/// Resolves foreground and subtle tint colors for [PolyglotToolAccent] using
/// the active [PolyglotColors] theme extension.
({Color foreground, Color background, Color border}) resolvePolyglotToolColors(
  PolyglotColors colors,
  PolyglotToolAccent accent, {
  required bool isDark,
  bool isError = false,
}) {
  if (isError) {
    return (
      foreground: colors.statusDanger,
      background: colors.statusDanger.withValues(alpha: isDark ? 0.16 : 0.11),
      border: colors.statusDanger.withValues(alpha: isDark ? 0.36 : 0.26),
    );
  }
  return switch (accent) {
    PolyglotToolAccent.primary => (
      foreground: colors.accentPrimary,
      background: colors.accentPrimary.withValues(alpha: isDark ? 0.16 : 0.12),
      border: colors.accentPrimary.withValues(alpha: isDark ? 0.34 : 0.24),
    ),
    PolyglotToolAccent.secondary => (
      foreground: colors.accentSecondary,
      background: colors.accentSecondary.withValues(alpha: isDark ? 0.16 : 0.12),
      border: colors.accentSecondary.withValues(alpha: isDark ? 0.32 : 0.24),
    ),
    PolyglotToolAccent.subtle => (
      foreground: colors.textSecondary,
      background: colors.bgSubtle,
      border: colors.borderSubtle.withValues(alpha: 0.75),
    ),
  };
}

/// Compact semantic badge (`[icon] SESSION` / `CTRL` / `PHONE`) styled with
/// [PolyglotColors] for collapsed tool-call rows and cards across Desktop and
/// Mobile.
final class PolyglotToolBadge extends StatelessWidget {
  const PolyglotToolBadge({
    super.key,
    required this.presentation,
    this.showIcon = true,
    this.iconOnly = false,
  });

  final PolyglotToolPresentation presentation;
  final bool showIcon;
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final palette = resolvePolyglotToolColors(
      context.colors,
      presentation.accent,
      isDark: context.isDark,
      isError: presentation.isError,
    );
    if (iconOnly) {
      return Icon(presentation.icon, size: 14, color: palette.foreground);
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showIcon) ...[
            Icon(presentation.icon, size: 11, color: palette.foreground),
            const SizedBox(width: 3.5),
          ],
          Text(
            presentation.badgeLabel,
            maxLines: 1,
            softWrap: false,
            style: PolyglotTypography.monoBadge(
              palette.foreground,
              size: showIcon ? 9.5 : 9,
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact semantic chip for a Polyglot built-in MCP tool presentation
/// (Wave 0 TD-004a). Flex-ellipsizes cleanly for `360px` narrow Mobile screens.
final class PolyglotToolPortalChip extends StatelessWidget {
  const PolyglotToolPortalChip({
    super.key,
    required this.presentation,
    this.onOpenPortal,
    this.compact = false,
    this.maxWidth,
    this.labelOverride,
  });

  final PolyglotToolPresentation presentation;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenPortal;
  final bool compact;
  final double? maxWidth;
  final String? labelOverride;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final palette = resolvePolyglotToolColors(
      colors,
      presentation.accent,
      isDark: context.isDark,
      isError: presentation.isError,
    );
    final target = presentation.portalTarget;
    final interactive =
        presentation.hasNavigablePortal &&
        target != null &&
        onOpenPortal != null;

    final chip = PolyglotChip(
      onTap: interactive ? () => onOpenPortal!(target) : null,
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 7 : 9,
        vertical: compact ? 2.5 : 4,
      ),
      borderRadius: compact ? 5 : 7,
      backgroundColor: interactive ? colors.bgAccentSubtle : palette.background,
      borderColor: palette.border,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            presentation.icon,
            size: compact ? 11.5 : 12.5,
            color: palette.foreground,
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              _resolveChipLabel(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
              style: PolyglotTypography.uiLabel(
                interactive ? palette.foreground : colors.textSecondary,
                size: compact ? 10.5 : 11,
                weight: interactive ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
          if (interactive) ...[
            const SizedBox(width: 4),
            Icon(
              Icons.north_east_rounded,
              size: compact ? 10.5 : 11.5,
              color: palette.foreground,
            ),
          ],
        ],
      ),
    );

    return maxWidth != null
        ? ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth!),
            child: chip,
          )
        : chip;
  }

  String _resolveChipLabel() {
    final override = labelOverride?.trim();
    if (override != null && override.isNotEmpty) return override;
    final target = presentation.portalTarget;
    if (presentation.category == PolyglotToolCategory.sessionPortal &&
        target != null &&
        target.isNavigable) {
      final base = target.shortLabel;
      if (compact) return base;
      final nodeDisplay = target.effectiveNodeLabel;
      return (nodeDisplay != null && !base.contains('@'))
          ? '$base · @$nodeDisplay'
          : base;
    }
    return presentation.headerLine;
  }
}

/// Calm Aerospace summary card for expanded Polyglot MCP tool calls across
/// Desktop and Mobile transcripts (Wave 0 TD-004a).
final class PolyglotToolSummaryCard extends StatelessWidget {
  const PolyglotToolSummaryCard({
    super.key,
    required this.presentation,
    this.onOpenPortal,
  });

  final PolyglotToolPresentation presentation;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenPortal;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final palette = resolvePolyglotToolColors(
      colors,
      presentation.accent,
      isDark: context.isDark,
      isError: presentation.isError,
    );
    final showPortalChip =
        presentation.hasNavigablePortal && onOpenPortal != null;

    if (presentation.category == PolyglotToolCategory.sessionPortal &&
        !presentation.isError) {
      return _buildSlimSessionPortalCard(
        context,
        colors: colors,
        palette: palette,
        showPortalChip: showPortalChip,
      );
    }

    return Container(
      key: ValueKey<String>(
        'polyglot-tool-card-${presentation.canonicalToolName}',
      ),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(9),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(presentation.icon, size: 13.5, color: palette.foreground),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    presentation.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      presentation.isError
                          ? colors.statusDanger
                          : colors.textPrimary,
                      size: 12,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                PolyglotToolBadge(presentation: presentation, showIcon: false),
              ],
            ),
            if (presentation.summary != null &&
                presentation.summary!.trim().isNotEmpty) ...[
              const SizedBox(height: 5),
              Text(
                presentation.summary!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.mono(
                  colors.textSecondary,
                  size: 11,
                  height: 1.4,
                ),
              ),
            ],
            if (showPortalChip || presentation.metadataChips.isNotEmpty) ...[
              const SizedBox(height: 8),
              LayoutBuilder(
                builder: (context, constraints) {
                  final portalMaxWidth = constraints.maxWidth.isFinite
                      ? constraints.maxWidth
                      : 280.0;
                  return Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (showPortalChip)
                        SelectionContainer.disabled(
                          child: PolyglotToolPortalChip(
                            key: ValueKey<String>(
                              'polyglot-tool-card-portal-${presentation.canonicalToolName}',
                            ),
                            presentation: presentation,
                            onOpenPortal: onOpenPortal,
                            maxWidth: portalMaxWidth,
                          ),
                        ),
                      for (final chip in presentation.metadataChips)
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: portalMaxWidth),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              color: colors.bgElevated,
                              borderRadius: BorderRadius.circular(5),
                              border: Border.all(
                                color: colors.borderSubtle.withValues(
                                  alpha: 0.7,
                                ),
                              ),
                            ),
                            child: Text(
                              chip,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.monoBadge(
                                colors.textMuted,
                                size: 10,
                                weight: FontWeight.w400,
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSlimSessionPortalCard(
    BuildContext context, {
    required PolyglotColors colors,
    required ({Color foreground, Color background, Color border}) palette,
    required bool showPortalChip,
  }) {
    final target = presentation.portalTarget;
    final headline = (target != null && target.isNavigable)
        ? target.shortLabel
        : presentation.title;
    final nodeDisplay = target?.effectiveNodeLabel;
    final detailParts = <String>[
      if (nodeDisplay != null && nodeDisplay.isNotEmpty) nodeDisplay,
      for (final chip in presentation.metadataChips)
        if (!chip.startsWith('@')) chip,
    ];
    final metadataLine = detailParts.join(' · ');

    return Container(
      key: ValueKey<String>(
        'polyglot-tool-card-${presentation.canonicalToolName}',
      ),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(9),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(11, 8, 11, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(presentation.icon, size: 14, color: palette.foreground),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    headline,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12,
                      weight: FontWeight.w600,
                    ),
                  ),
                  if (metadataLine.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      metadataLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.mono(
                        colors.textSecondary,
                        size: 10.5,
                        height: 1.3,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (showPortalChip) ...[
              const SizedBox(width: 8),
              SelectionContainer.disabled(
                child: PolyglotToolPortalChip(
                  key: ValueKey<String>(
                    'polyglot-tool-card-portal-${presentation.canonicalToolName}',
                  ),
                  presentation: presentation,
                  onOpenPortal: onOpenPortal,
                  compact: true,
                  labelOverride: 'Open',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
