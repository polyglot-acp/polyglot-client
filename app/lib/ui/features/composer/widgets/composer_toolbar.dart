import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../agents/agent_profile.dart';
import '../../../../agents/agent_registry.dart';
import '../../../../infra/desktop_window.dart';
import '../../../../infra/hub_protocol.dart';
import '../../../../l10n/l10n.dart';
import '../../../../session/transcript_models.dart';
import '../../../design/aerospace_icons.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../../../design/provider_icon.dart';
import '../markdown_text_controller.dart';
import 'composer_menu_primitives.dart';
import 'composer_pickers.dart';
import 'composer_status_pills.dart';

/// Compact token formatter shared by the composer orbital context meter.
String formatComposerTokenCount(int count) {
  if (count >= 1000000) {
    final m = count / 1000000;
    return '${m == m.roundToDouble() ? m.toInt() : m.toStringAsFixed(1)}M';
  }
  if (count >= 1000) {
    return '${(count / 1000).toStringAsFixed(1)}K';
  }
  return '$count';
}

/// Single-line responsive composer toolbar that smoothly truncates chip labels
/// as horizontal space narrows, then collapses secondary controls to icon-only
/// (preserving full tooltips and click menus) without wrapping.
final class ComposerResponsiveToolbar extends StatelessWidget {
  const ComposerResponsiveToolbar({
    super.key,
    required this.attachKey,
    required this.modelKey,
    required this.thoughtKey,
    required this.modeKey,
    required this.workspaceKey,
    required this.heroMode,
    required this.isBusy,
    required this.agentId,
    required this.agentName,
    required this.providerKind,
    required this.agentRegistry,
    required this.remoteAgents,
    required this.modelLabel,
    required this.modelConfigOption,
    required this.legacyModels,
    required this.hasSelectModel,
    required this.hasSwitchProviderModel,
    required this.thoughtLevelConfigOption,
    required this.hasSelectThoughtLevel,
    required this.isFastModeEnabled,
    required this.modeLabel,
    required this.currentModeId,
    required this.availableModes,
    required this.hasSelectMode,
    required this.isCollaborationPlanEnabled,
    required this.markdownPreviewMode,
    required this.draftText,
    required this.focusDialogOpen,
    required this.showBroadcastToggle,
    required this.broadcastMode,
    required this.hasPendingFork,
    required this.broadcastSlotCount,
    required this.includeWorkspace,
    required this.workspacePath,
    required this.activeRemoteNode,
    required this.canSelectWorkspaceOrRemote,
    required this.includeContextMeter,
    required this.contextUsed,
    required this.contextSize,
    required this.contextEffectiveLimit,
    required this.contextUsagePendingRefresh,
    required this.onShowAttachMenu,
    required this.onShowModelMenu,
    required this.onShowThoughtLevelMenu,
    required this.onShowModeMenu,
    required this.onToggleMarkdownPreview,
    required this.onOpenFocusMode,
    required this.onToggleBroadcastMode,
    required this.onShowWorkspaceMenu,
    this.onOpenUsage,
  });

  final GlobalKey attachKey;
  final GlobalKey modelKey;
  final GlobalKey thoughtKey;
  final GlobalKey modeKey;
  final GlobalKey workspaceKey;
  final bool heroMode;
  final bool isBusy;
  final String agentId;
  final String agentName;
  final AgentProviderKind providerKind;
  final AgentRegistry? agentRegistry;
  final List<HubRemoteAgent> remoteAgents;
  final String? modelLabel;
  final ConfigOption? modelConfigOption;
  final SessionModels? legacyModels;
  final bool hasSelectModel;
  final bool hasSwitchProviderModel;
  final ConfigOption? thoughtLevelConfigOption;
  final bool hasSelectThoughtLevel;
  final bool isFastModeEnabled;
  final String? modeLabel;
  final String? currentModeId;
  final List<ModeInfo> availableModes;
  final bool hasSelectMode;
  final bool isCollaborationPlanEnabled;
  final bool markdownPreviewMode;
  final String draftText;
  final bool focusDialogOpen;
  final bool showBroadcastToggle;
  final bool broadcastMode;
  final bool hasPendingFork;
  final int broadcastSlotCount;
  final bool includeWorkspace;
  final String? workspacePath;
  final HubNodeInfo? activeRemoteNode;
  final bool canSelectWorkspaceOrRemote;
  final bool includeContextMeter;
  final int contextUsed;
  final int contextSize;
  final int? contextEffectiveLimit;
  final bool contextUsagePendingRefresh;
  final VoidCallback onShowAttachMenu;
  final VoidCallback onShowModelMenu;
  final VoidCallback onShowThoughtLevelMenu;
  final VoidCallback onShowModeMenu;
  final VoidCallback onToggleMarkdownPreview;
  final VoidCallback onOpenFocusMode;
  final VoidCallback onToggleBroadcastMode;
  final VoidCallback onShowWorkspaceMenu;
  final VoidCallback? onOpenUsage;

  bool get _hasThoughtLevel =>
      thoughtLevelConfigOption != null &&
      thoughtLevelConfigOption!.options.isNotEmpty;

  bool get _hasModes => availableModes.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final showMdPreview =
            markdownPreviewMode ||
            MarkdownInputActions.containsMarkdownSyntax(draftText);
        final mdBump = showMdPreview ? 28.0 : 0.0;

        final showDots = includeWorkspace
            ? w >= 540 + mdBump
            : w >= 440 + mdBump;
        final showEffortLabel = includeWorkspace
            ? w >= 540 + mdBump
            : w >= 440 + mdBump;
        final showModeLabel = includeWorkspace
            ? w >= 380 + mdBump
            : w >= 320 + mdBump;
        final showWorkspaceLabel = includeWorkspace && w >= 380 + mdBump;
        final showContextLabel = includeContextMeter && w >= 380 + mdBump;
        final showModelLabel = includeWorkspace
            ? w >= 260 + mdBump
            : w >= 240 + mdBump;
        final compactPadding = !showDots;

        final gap = compactPadding ? 3.0 : 4.0;
        final children = <Widget>[
          Padding(
            padding: EdgeInsets.only(right: compactPadding ? 4 : 6),
            child: _buildAttachPlusButton(context, colors),
          ),
          if (showModelLabel)
            Flexible(
              flex: 4,
              child: _buildUnifiedModelControl(
                context,
                colors,
                showLabel: true,
                compact: compactPadding,
              ),
            )
          else
            _buildUnifiedModelControl(
              context,
              colors,
              showLabel: false,
              compact: true,
            ),
          if (_hasThoughtLevel) ...[
            SizedBox(width: gap),
            if (showDots) ...[
              ComposerMicroDot(color: colors.textMuted),
              SizedBox(width: gap),
            ],
            if (showEffortLabel)
              Flexible(
                flex: 2,
                child: _buildInlineEffortControl(
                  context,
                  colors,
                  showLabel: true,
                  compact: compactPadding,
                ),
              )
            else
              _buildInlineEffortControl(
                context,
                colors,
                showLabel: false,
                compact: true,
              ),
          ],
          if (_hasModes) ...[
            SizedBox(width: gap),
            if (showDots) ...[
              ComposerMicroDot(color: colors.textMuted),
              SizedBox(width: gap),
            ],
            if (showModeLabel)
              Flexible(
                flex: 4,
                child: _buildInlineModeControl(
                  context,
                  colors,
                  showLabel: true,
                  compact: compactPadding,
                ),
              )
            else
              _buildInlineModeControl(
                context,
                colors,
                showLabel: false,
                compact: true,
              ),
          ],
          if (showMdPreview) ...[
            SizedBox(width: gap),
            ComposerMarkdownPreviewToggle(
              isPreviewMode: markdownPreviewMode,
              onToggle: onToggleMarkdownPreview,
            ),
          ],
          SizedBox(width: gap),
          ComposerFocusModeButton(
            text: draftText,
            focusDialogOpen: focusDialogOpen,
            onTap: onOpenFocusMode,
          ),
          if (showBroadcastToggle) ...[
            SizedBox(width: gap),
            ComposerBroadcastToggleButton(
              broadcastMode: broadcastMode,
              hasPendingFork: hasPendingFork,
              activeCount: broadcastSlotCount,
              onTap: onToggleBroadcastMode,
            ),
          ],
          if (includeWorkspace) ...[
            SizedBox(width: gap),
            if (showWorkspaceLabel)
              Flexible(
                flex: 4,
                child: _buildHeroWorkspaceChip(
                  context,
                  colors,
                  showLabel: true,
                  compact: compactPadding,
                  maxTextWidth: w >= 620 ? 200 : 145,
                ),
              )
            else
              _buildHeroWorkspaceChip(
                context,
                colors,
                showLabel: false,
                compact: true,
              ),
          ],
          if (includeContextMeter) ...[
            SizedBox(width: gap),
            _buildContextRingMeter(
              context,
              colors,
              showLabel: showContextLabel,
            ),
          ],
        ];

        if (w < 210) {
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: children,
            ),
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: children,
        );
      },
    );
  }

  Widget _buildAttachPlusButton(BuildContext context, PolyglotColors colors) =>
      ComposerGhostInlineTrigger(
        key: attachKey,
        onTap: onShowAttachMenu,
        tooltip: context.l10n.composerAttachTooltip,
        restingBackground: colors.bgHover.withValues(alpha: 0.65),
        padding: const EdgeInsets.all(5),
        child: Icon(
          PolyglotIcons.newSession,
          size: 14,
          color: colors.textSecondary,
        ),
      );

  Widget _buildUnifiedModelControl(
    BuildContext context,
    PolyglotColors colors, {
    bool showLabel = true,
    bool compact = false,
  }) {
    final verifiedModels = resolveVerifiedActiveComposerModelChoices(
      agentId: agentId,
      modelConfigOption: modelConfigOption,
      legacyModels: legacyModels,
      agentRegistry: agentRegistry,
      remoteAgents: remoteAgents,
    );
    final canOpen =
        (remoteAgents.isNotEmpty && hasSwitchProviderModel) ||
        (agentRegistry != null && hasSwitchProviderModel) ||
        (hasSelectModel && verifiedModels.isNotEmpty);
    final rawChoices = resolveAvailableComposerModelChoices(
      modelConfigOption: modelConfigOption,
      legacyModels: legacyModels,
    );
    final liveRejectedAsStale = rawChoices.isNotEmpty && verifiedModels.isEmpty;
    final display =
        (!liveRejectedAsStale && modelLabel != null && modelLabel!.isNotEmpty)
        ? modelLabel!
        : (!liveRejectedAsStale
              ? (modelConfigOption?.currentLabel ?? agentName)
              : agentName);
    return ComposerGhostInlineTrigger(
      key: modelKey,
      onTap: canOpen ? onShowModelMenu : null,
      tooltip: isBusy
          ? context.l10n.composerModelBusyTooltip(agentName, display)
          : '$agentName · $display',
      padding: showLabel
          ? EdgeInsets.symmetric(horizontal: compact ? 6 : 8, vertical: 4)
          : const EdgeInsets.all(5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ProviderIcon(kind: providerKind, size: 13, branded: true),
          if (showLabel) ...[
            const SizedBox(width: 6),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 185),
                child: Text(
                  display,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
            ),
            if (canOpen) ...[
              const SizedBox(width: 4),
              Icon(
                PolyglotIcons.chevronDown,
                size: 13.5,
                color: colors.textMuted,
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildInlineEffortControl(
    BuildContext context,
    PolyglotColors colors, {
    bool showLabel = true,
    bool compact = false,
  }) {
    final opt = thoughtLevelConfigOption!;
    final interactive = hasSelectThoughtLevel;
    final phase = lunarPhaseForOption(opt.options, opt.currentValue);
    return ComposerGhostInlineTrigger(
      key: thoughtKey,
      onTap: interactive ? onShowThoughtLevelMenu : null,
      tooltip: isFastModeEnabled
          ? context.l10n.composerEffortFastTooltip(opt.name, opt.currentLabel)
          : '${opt.name}: ${opt.currentLabel}',
      padding: showLabel
          ? EdgeInsets.symmetric(horizontal: compact ? 5 : 7, vertical: 4)
          : const EdgeInsets.all(5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          LunarPhaseIcon(phase: phase, size: 13.5, glowActive: phase > 0.02),
          if (showLabel) ...[
            const SizedBox(width: 5.5),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 120),
                child: Text(
                  opt.currentLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 11.5,
                  ),
                ),
              ),
            ),
          ],
          if (isFastModeEnabled) ...[
            SizedBox(width: showLabel ? 4 : 2),
            FastBoltGlyph(color: colors.accentSecondary, size: 11.5),
          ],
          if (showLabel && interactive) ...[
            const SizedBox(width: 3),
            Icon(
              PolyglotIcons.chevronDown,
              size: 13.5,
              color: colors.textMuted,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildInlineModeControl(
    BuildContext context,
    PolyglotColors colors, {
    bool showLabel = true,
    bool compact = false,
  }) {
    final l10n = context.l10n;
    final interactive = hasSelectMode;
    String? matchedModeName;
    if (currentModeId == SessionSnapshot.bypassPermissionsModeId) {
      matchedModeName = l10n.settingsModeBypassPermissions;
    } else {
      for (final m in availableModes) {
        if (m.id == currentModeId) {
          matchedModeName = m.name;
          break;
        }
      }
    }
    final rawLabel =
        modeLabel ?? matchedModeName ?? currentModeId ?? l10n.commonDefault;
    final label =
        currentModeId == SessionSnapshot.bypassPermissionsModeId ||
            rawLabel == SessionSnapshot.bypassPermissionsModeLabel
        ? l10n.settingsModeBypassPermissions
        : rawLabel;
    final kind = approvalModeKindForId(currentModeId);
    final isPlan = kind == ApprovalModeKind.plan || isCollaborationPlanEnabled;
    final isBypass = !isPlan && kind == ApprovalModeKind.bypass;
    final isElevated =
        !isPlan &&
        !isBypass &&
        (kind == ApprovalModeKind.auto || kind == ApprovalModeKind.acceptEdits);

    final bypassColor = context.isDark
        ? const Color(0xFFF59E0B)
        : const Color(0xFFD97706);
    final fg = isPlan
        ? colors.accentPrimary
        : (isBypass
              ? bypassColor
              : (isElevated ? colors.statusOk : colors.textSecondary));
    final iconColor = isPlan
        ? colors.accentPrimary
        : (isBypass
              ? bypassColor
              : (isElevated ? colors.statusOk : colors.textMuted));

    return ComposerGhostInlineTrigger(
      key: modeKey,
      onTap: interactive ? onShowModeMenu : null,
      tooltip: isPlan
          ? l10n.composerWorkflowPlanTooltip(label)
          : l10n.composerApprovalLevelTooltip(label),
      padding: showLabel
          ? EdgeInsets.symmetric(horizontal: compact ? 5 : 7, vertical: 4)
          : const EdgeInsets.all(5),
      restingBackground: isPlan
          ? colors.bgAccentSubtle
          : (isBypass
                ? bypassColor.withValues(alpha: context.isDark ? 0.16 : 0.12)
                : (isElevated
                      ? colors.statusOkSubtle.withValues(alpha: 0.75)
                      : null)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedApprovalModeIcon(
            kind: isPlan ? ApprovalModeKind.plan : kind,
            color: iconColor,
            size: 13.5,
            glowActive: true,
            glowIntensity: isPlan || isBypass
                ? 1.0
                : (isElevated ? 0.92 : 0.65),
          ),
          if (showLabel) ...[
            const SizedBox(width: 5),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 165),
                child: Text(
                  isCollaborationPlanEnabled
                      ? l10n.composerModeWithPlan(label)
                      : label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    fg,
                    size: 11.5,
                    weight: isPlan || isBypass
                        ? FontWeight.w600
                        : FontWeight.w500,
                  ),
                ),
              ),
            ),
            if (interactive) ...[
              const SizedBox(width: 3),
              Icon(
                PolyglotIcons.chevronDown,
                size: 13.5,
                color: isPlan
                    ? colors.accentPrimary
                    : (isBypass ? bypassColor : colors.textMuted),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildContextRingMeter(
    BuildContext context,
    PolyglotColors colors, {
    bool showLabel = true,
  }) {
    final denom = (contextEffectiveLimit != null && contextEffectiveLimit! > 0)
        ? contextEffectiveLimit!
        : contextSize;
    final pendingRefresh = contextUsagePendingRefresh;
    final fraction = (denom > 0 && !pendingRefresh)
        ? (contextUsed / denom).clamp(0.0, 1.0)
        : 0.0;
    final pct = pendingRefresh
        ? '--'
        : (fraction * 100).toStringAsFixed(fraction < 0.1 ? 1 : 0);
    final usedText = pendingRefresh
        ? '--'
        : formatComposerTokenCount(contextUsed);
    final totalText = formatComposerTokenCount(denom);
    final child = Padding(
      padding: showLabel
          ? const EdgeInsets.symmetric(horizontal: 5, vertical: 3)
          : const EdgeInsets.all(5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          OrbitalContextRing(fraction: fraction, size: 13.5),
          if (showLabel) ...[
            const SizedBox(width: 6),
            Text(
              usedText,
              style: PolyglotTypography.monoBadge(
                colors.textMuted,
                size: 10.5,
                weight: FontWeight.w400,
              ),
            ),
          ],
        ],
      ),
    );
    final l10n = context.l10n;
    final hasBudget =
        contextEffectiveLimit != null &&
        contextEffectiveLimit! > 0 &&
        (contextSize <= 0 || contextEffectiveLimit! < contextSize);
    final tooltipLines = <String>[
      if (pendingRefresh) l10n.statusBarCompactedPendingRefresh,
      if (hasBudget)
        pendingRefresh
            ? l10n.statusBarTooltipBudgetPending(totalText)
            : l10n.statusBarTooltipBudget(usedText, totalText, pct)
      else if (pendingRefresh && contextSize > 0)
        l10n.statusBarTooltipCapacityPending(
          formatComposerTokenCount(contextSize),
        )
      else if (!pendingRefresh)
        onOpenUsage != null
            ? l10n.composerContextTooltipClickable(usedText, totalText, pct)
            : l10n.composerContextTooltip(usedText, totalText, pct),
      if (hasBudget && contextSize > 0)
        pendingRefresh
            ? l10n.statusBarTooltipCapacityPending(
                formatComposerTokenCount(contextSize),
              )
            : l10n.statusBarTooltipCapacity(
                usedText,
                formatComposerTokenCount(contextSize),
                ((contextUsed / contextSize).clamp(0.0, 1.0) * 100)
                    .toStringAsFixed(1),
              ),
      if ((hasBudget || pendingRefresh) && onOpenUsage != null)
        l10n.statusBarTooltipOpenUsage,
    ];
    return ComposerGhostInlineTrigger(
      onTap: onOpenUsage,
      tooltip: tooltipLines.join('\n'),
      padding: EdgeInsets.zero,
      child: child,
    );
  }

  Widget _buildHeroWorkspaceChip(
    BuildContext context,
    PolyglotColors colors, {
    bool showLabel = true,
    bool compact = false,
    double maxTextWidth = 145,
  }) {
    final l10n = context.l10n;
    final ws = workspacePath;
    final hasFolder = ws != null && ws.isNotEmpty;
    final remoteNode = heroMode ? activeRemoteNode : null;
    final isRemote = remoteNode != null;
    final uplinkAccent = composerDeepSpaceAccent(context);
    final label = hasFolder
        ? DesktopWindow.crossOsBasename(ws)
        : l10n.composerNoFolder;

    return ComposerGhostInlineTrigger(
      key: workspaceKey,
      onTap: canSelectWorkspaceOrRemote ? onShowWorkspaceMenu : null,
      tooltip: isRemote
          ? (hasFolder
                ? '${remoteNode.name} · $ws'
                : '${remoteNode.name} · ${l10n.composerNoFolder}')
          : (hasFolder ? ws : l10n.composerNoFolderAttachedTooltip),
      padding: showLabel
          ? EdgeInsets.symmetric(horizontal: compact ? 6 : 8, vertical: 5)
          : const EdgeInsets.all(5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            hasFolder ? PolyglotIcons.folder : PolyglotIcons.folderOff,
            size: 13.5,
            color: isRemote
                ? uplinkAccent
                : (hasFolder ? colors.textSecondary : colors.textMuted),
          ),
          if (showLabel) ...[
            const SizedBox(width: 5.5),
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxTextWidth),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    hasFolder ? colors.textSecondary : colors.textMuted,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
            ),
            if (canSelectWorkspaceOrRemote) ...[
              const SizedBox(width: 3),
              Icon(
                PolyglotIcons.chevronDown,
                size: 13.5,
                color: colors.textMuted,
              ),
            ],
          ],
        ],
      ),
    );
  }
}
