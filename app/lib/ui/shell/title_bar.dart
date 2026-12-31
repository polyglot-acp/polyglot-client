import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import '../../agents/agent_profile.dart';
import '../../infra/desktop_window.dart';
import '../../l10n/l10n.dart';
import '../../services/command_registry.dart';
import '../../session/transcript_models.dart';
import '../design/glow_layer.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../design/primitives.dart';
import '../design/provider_icon.dart';

/// Custom integrated `40px` desktop title bar with native caption controls,
/// quiet immutable workspace breadcrumb, border-diet pills, and mathematically
/// centered window title.
final class PolyglotTitleBar extends StatelessWidget {
  const PolyglotTitleBar({
    super.key,
    required this.isSidebarOpen,
    required this.isContextPanelOpen,
    required this.isPaletteOpen,
    required this.isMaximized,
    required this.onToggleSidebar,
    required this.onToggleContextPanel,
    required this.onOpenPalette,
    this.remoteNodeLabel,
    this.workspaceLabel,
    this.sessionTitle,
    this.activeProviderKind,
    this.statusColor,
    this.isBusy = false,
    this.planProgress,
    this.onOpenPlan,
    this.onForkReview,
    this.curationPill,
    this.knowledgePill,
    this.jumpBreadcrumb,
    this.showChainOfThought = true,
    this.onToggleChainOfThought,
    this.onOpenQuickPrompt,
    this.quickPromptShortcutLabel,
    this.sidebarShortcutLabel,
    this.contextPanelShortcutLabel,
    this.paletteShortcutLabel,
  });

  static const double height = 40;

  final bool isSidebarOpen;
  final bool isContextPanelOpen;
  final bool isPaletteOpen;
  final bool isMaximized;
  final VoidCallback onToggleSidebar;
  final VoidCallback onToggleContextPanel;
  final VoidCallback onOpenPalette;

  /// Quiet remote node origin badge shown when inspecting a remote session.
  final String? remoteNodeLabel;

  /// Quiet read-only workspace folder name shown alongside active session title.
  final String? workspaceLabel;
  final String? sessionTitle;
  final AgentProviderKind? activeProviderKind;
  final Color? statusColor;
  final bool isBusy;
  final PlanProgress? planProgress;
  final VoidCallback? onOpenPlan;
  final VoidCallback? onForkReview;
  final Widget? curationPill;
  final Widget? knowledgePill;
  final Widget? jumpBreadcrumb;
  final bool showChainOfThought;
  final VoidCallback? onToggleChainOfThought;
  final VoidCallback? onOpenQuickPrompt;
  final String? quickPromptShortcutLabel;
  final String? sidebarShortcutLabel;
  final String? contextPanelShortcutLabel;
  final String? paletteShortcutLabel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final brightness = Theme.of(context).brightness;
    final isFocused = PolyglotWindowScope.isFocusedOf(context);
    final isMac = !Platform.isWindows && Platform.isMacOS;
    final showWindowsCaptions = DesktopWindow.isSupported && !isMac;
    final sidebarShortcut =
        sidebarShortcutLabel ?? DefaultShortcuts.toggleSidebar.platformLabel;
    final contextShortcut =
        contextPanelShortcutLabel ??
        DefaultShortcuts.toggleContextPanel.platformLabel;
    final paletteShortcut =
        paletteShortcutLabel ?? DefaultShortcuts.commandPalette.platformLabel;
    final quickPromptShortcut =
        quickPromptShortcutLabel ?? DefaultShortcuts.quickPrompt.platformLabel;

    return Container(
      height: PolyglotTitleBar.height,
      decoration: BoxDecoration(
        color: colors.bgSubtle.withValues(
          alpha: brightness == Brightness.dark ? 0.56 : 0.52,
        ),
        border: Border(
          bottom: BorderSide(
            color: colors.borderSubtle.withValues(alpha: 0.45),
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final hasPlanPill =
              planProgress != null &&
              planProgress!.isNotEmpty &&
              onOpenPlan != null;
          final hasForkButton = onForkReview != null && sessionTitle != null;
          final hasCurationPill = curationPill != null;
          final hasKnowledgePill = knowledgePill != null;
          final hasJumpBreadcrumb = jumpBreadcrumb != null;
          const double maxKnowledgePillWidth = 280.0;
          const double maxJumpBreadcrumbWidth = 240.0;
          final compactForkButton =
              (hasKnowledgePill || hasJumpBreadcrumb) &&
              constraints.maxWidth < 960;
          final rightFixedWidth =
              (showWindowsCaptions ? 270.0 : 136.0) +
              (hasCurationPill ? 128.0 : 0.0) +
              (hasPlanPill ? 92.0 : 0.0) +
              (hasForkButton ? (compactForkButton ? 38.0 : 114.0) : 0.0) +
              (onToggleChainOfThought != null ? 34.0 : 0.0) +
              (onOpenQuickPrompt != null ? 34.0 : 0.0);
          final leftFixedWidth = isMac ? 130.0 : 64.0;

          // Bound Stage 2 pills with explicit width budgets instead of mixing
          // `Flexible(fit: FlexFit.loose)` siblings with `Spacer()`. Mixing
          // loose `Flexible` widgets with `Spacer()` causes `RenderFlex` to
          // divide free space by flex weight and leave unused loose capacity
          // after the right rail, pulling caption buttons off the right edge.
          final stage2Budget =
              (constraints.maxWidth -
                      leftFixedWidth -
                      rightFixedWidth -
                      48.0 -
                      (hasJumpBreadcrumb ? 6.0 : 0.0) -
                      (hasKnowledgePill ? 6.0 : 0.0))
                  .clamp(0.0, double.infinity);
          final double jumpBreadcrumbMaxWidth;
          final double knowledgePillMaxWidth;
          if (hasJumpBreadcrumb && hasKnowledgePill) {
            jumpBreadcrumbMaxWidth = (stage2Budget * 2 / 5).clamp(
              24.0,
              maxJumpBreadcrumbWidth,
            );
            knowledgePillMaxWidth = (stage2Budget * 3 / 5).clamp(
              24.0,
              maxKnowledgePillWidth,
            );
          } else if (hasJumpBreadcrumb) {
            jumpBreadcrumbMaxWidth = stage2Budget.clamp(
              24.0,
              maxJumpBreadcrumbWidth,
            );
            knowledgePillMaxWidth = 0.0;
          } else if (hasKnowledgePill) {
            jumpBreadcrumbMaxWidth = 0.0;
            knowledgePillMaxWidth = stage2Budget.clamp(
              24.0,
              maxKnowledgePillWidth,
            );
          } else {
            jumpBreadcrumbMaxWidth = 0.0;
            knowledgePillMaxWidth = 0.0;
          }

          final rightRailWidth =
              rightFixedWidth +
              (hasKnowledgePill ? knowledgePillMaxWidth + 6.0 : 0.0);
          final leftRailWidth =
              leftFixedWidth +
              (hasJumpBreadcrumb ? jumpBreadcrumbMaxWidth + 6.0 : 0.0);
          final symmetricClearance = rightRailWidth > leftRailWidth
              ? rightRailWidth
              : leftRailWidth;
          final minTrueCenterWidth =
              (sessionTitle == null || sessionTitle!.isEmpty) ? 100.0 : 260.0;
          final canTrueCenter =
              constraints.maxWidth - (symmetricClearance * 2) >=
              minTrueCenterWidth;

          return Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: DragToMoveArea(
                  window: DesktopWindow.current,
                  child: const ColoredBox(color: Colors.transparent),
                ),
              ),
              if (canTrueCenter)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: symmetricClearance,
                      ),
                      child: Center(
                        child: AnimatedOpacity(
                          opacity: isFocused ? 1.0 : 0.65,
                          duration: PolyglotMotion.fast(context),
                          child: _buildTitleCenter(colors),
                        ),
                      ),
                    ),
                  ),
                ),
              Row(
                children: [
                  SizedBox(width: isMac ? 80 : 10),
                  PolyglotIconButton(
                    icon: PolyglotIcons.sidebar,
                    tooltip: l10n.toggleSidebarTooltip(sidebarShortcut),
                    active: isSidebarOpen,
                    onPressed: onToggleSidebar,
                  ),
                  if (hasJumpBreadcrumb)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: jumpBreadcrumbMaxWidth,
                        ),
                        child: jumpBreadcrumb!,
                      ),
                    ),
                  if (canTrueCenter)
                    const Spacer()
                  else
                    Expanded(
                      child: IgnorePointer(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Center(
                            child: AnimatedOpacity(
                              opacity: isFocused ? 1.0 : 0.65,
                              duration: PolyglotMotion.fast(context),
                              child: _buildTitleCenter(colors),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (hasKnowledgePill)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: knowledgePillMaxWidth,
                        ),
                        child: knowledgePill!,
                      ),
                    ),
                  if (hasCurationPill) ...[
                    curationPill!,
                    const SizedBox(width: 6),
                  ],
                  if (hasForkButton) ...[
                    _ReviewWithPillButton(
                      onTap: onForkReview!,
                      compact: compactForkButton,
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (hasPlanPill) ...[
                    _PlanProgressPill(
                      progress: planProgress!,
                      onTap: onOpenPlan!,
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (onToggleChainOfThought != null) ...[
                    PolyglotIconButton(
                      key: const ValueKey<String>('titlebar-toggle-cot'),
                      icon: Icons.psychology_outlined,
                      tooltip: showChainOfThought
                          ? l10n.toggleChainOfThoughtHideTooltip
                          : l10n.toggleChainOfThoughtShowTooltip,
                      active: showChainOfThought,
                      onPressed: onToggleChainOfThought,
                    ),
                    const SizedBox(width: 4),
                  ],
                  if (onOpenQuickPrompt != null) ...[
                    PolyglotIconButton(
                      icon: Icons.bolt_rounded,
                      tooltip: l10n.quickPromptButtonTooltip(
                        quickPromptShortcut,
                      ),
                      onPressed: onOpenQuickPrompt,
                    ),
                    const SizedBox(width: 4),
                  ],
                  _PalettePillButton(
                    active: isPaletteOpen,
                    shortcutLabel: paletteShortcut,
                    onTap: onOpenPalette,
                  ),
                  const SizedBox(width: 6),
                  PolyglotIconButton(
                    icon: PolyglotIcons.contextPanel,
                    tooltip: l10n.toggleContextPanelTooltip(contextShortcut),
                    active: isContextPanelOpen,
                    onPressed: onToggleContextPanel,
                  ),
                  SizedBox(width: showWindowsCaptions ? 8 : 12),
                  if (showWindowsCaptions) ...[
                    SizedBox(
                      height: PolyglotTitleBar.height,
                      child: WindowCaptionButton.minimize(
                        brightness: brightness,
                        onPressed: () {
                          final w = DesktopWindow.current;
                          if (w == null) return;
                          if (w.isMinimized) {
                            w.restore();
                          } else {
                            w.minimize();
                          }
                        },
                      ),
                    ),
                    SizedBox(
                      height: PolyglotTitleBar.height,
                      child: MaximizeButtonArea(
                        child: isMaximized
                            ? WindowCaptionButton.unmaximize(
                                brightness: brightness,
                                onPressed: () =>
                                    DesktopWindow.current?.unmaximize(),
                              )
                            : WindowCaptionButton.maximize(
                                brightness: brightness,
                                onPressed: () =>
                                    DesktopWindow.current?.maximize(),
                              ),
                      ),
                    ),
                    SizedBox(
                      height: PolyglotTitleBar.height,
                      child: WindowCaptionButton.close(
                        brightness: brightness,
                        onPressed: () => DesktopWindow.current?.close(),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTitleCenter(PolyglotColors colors) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        if (maxWidth < 24) return const SizedBox.shrink();
        final title = sessionTitle;
        if (title == null || title.isEmpty) {
          return Text(
            'Polyglot',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.heading(colors.textPrimary, size: 14.5),
          );
        }
        final ws = workspaceLabel;
        final remote = remoteNodeLabel;
        final showRemote =
            remote != null && remote.isNotEmpty && maxWidth >= 180;
        final showWorkspace = ws != null && ws.isNotEmpty && maxWidth >= 220;
        final showStatusDot = statusColor != null && maxWidth >= 48;
        final showProviderIcon = activeProviderKind != null && maxWidth >= 72;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showStatusDot) ...[
              StatusDot(color: statusColor!, size: 6.5, pulsing: isBusy),
              const SizedBox(width: 8),
            ],
            if (showRemote) ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 1.5,
                ),
                decoration: BoxDecoration(
                  color: colors.bgElevated,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.hub_outlined,
                      size: 10.5,
                      color: colors.textMuted,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      remote,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.monoBadge(
                        colors.textSecondary,
                        size: 10,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 7),
            ],
            if (showWorkspace) ...[
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 140),
                  child: Text(
                    ws,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 11.5,
                      weight: FontWeight.w400,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  '/',
                  style: PolyglotTypography.monoBadge(
                    colors.textMuted.withValues(alpha: 0.45),
                    size: 11.5,
                    weight: FontWeight.w400,
                  ),
                ),
              ),
            ],
            Flexible(
              flex: 2,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                ),
              ),
            ),
            if (showProviderIcon) ...[
              const SizedBox(width: 7),
              ProviderIcon(kind: activeProviderKind!, size: 13, branded: true),
            ],
          ],
        );
      },
    );
  }
}

final class _ReviewWithPillButton extends StatefulWidget {
  const _ReviewWithPillButton({required this.onTap, this.compact = false});
  final VoidCallback onTap;
  final bool compact;

  @override
  State<_ReviewWithPillButton> createState() => _ReviewWithPillButtonState();
}

final class _ReviewWithPillButtonState extends State<_ReviewWithPillButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(6);
    return Tooltip(
      message: context.l10n.reviewWithTooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: PolyglotMotion.fast(context),
            curve: PolyglotMotion.easeOut,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              color: _hovered
                  ? colors.bgHover
                  : colors.bgElevated.withValues(alpha: 0.72),
              borderRadius: radius,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ForkBranchGlyph(
                  color: _hovered ? colors.textPrimary : colors.textSecondary,
                  size: 12.5,
                ),
                if (!widget.compact) ...[
                  const SizedBox(width: 5),
                  Text(
                    context.l10n.reviewWithButton,
                    style: PolyglotTypography.uiLabel(
                      _hovered ? colors.textPrimary : colors.textSecondary,
                      size: 11,
                      weight: FontWeight.w500,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _PlanProgressPill extends StatefulWidget {
  const _PlanProgressPill({required this.progress, required this.onTap});

  final PlanProgress progress;
  final VoidCallback onTap;

  @override
  State<_PlanProgressPill> createState() => _PlanProgressPillState();
}

final class _PlanProgressPillState extends State<_PlanProgressPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final done = widget.progress.completed == widget.progress.total;
    final accent = done ? colors.statusOk : colors.accentSecondary;
    final radius = BorderRadius.circular(999);

    return Tooltip(
      message: context.l10n.planProgressTooltip(
        widget.progress.completed,
        widget.progress.total,
      ),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: done
                        ? colors.statusOkSubtle
                        : accent.withValues(
                            alpha: context.isDark ? 0.14 : 0.13,
                          ),
                    borderRadius: radius,
                  ),
                ),
              ),
              Positioned.fill(
                child: AnimatedOpacity(
                  opacity: _hovered ? 1.0 : 0.0,
                  duration: PolyglotMotion.fast(context),
                  curve: PolyglotMotion.easeOut,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.textPrimary.withValues(alpha: 0.06),
                      borderRadius: radius,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (done)
                      Icon(PolyglotIcons.check, size: 12, color: accent)
                    else
                      StatusDot(
                        color: accent,
                        size: 5.5,
                        pulsing: widget.progress.hasActiveWork,
                      ),
                    const SizedBox(width: 5.5),
                    Text(
                      context.l10n.planPillLabel(
                        widget.progress.completed,
                        widget.progress.total,
                      ),
                      style: PolyglotTypography.monoBadge(accent, size: 10.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _PalettePillButton extends StatefulWidget {
  const _PalettePillButton({
    required this.active,
    required this.shortcutLabel,
    required this.onTap,
  });

  final bool active;
  final String shortcutLabel;
  final VoidCallback onTap;

  @override
  State<_PalettePillButton> createState() => _PalettePillButtonState();
}

final class _PalettePillButtonState extends State<_PalettePillButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(6);
    final showHover = _hovered && !widget.active;

    return Tooltip(
      message: context.l10n.commandPaletteTooltip(widget.shortcutLabel),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: widget.active
                        ? colors.bgAccentSubtle
                        : colors.bgElevated.withValues(alpha: 0.72),
                    borderRadius: radius,
                  ),
                ),
              ),
              Positioned.fill(
                child: AnimatedOpacity(
                  opacity: showHover ? 1.0 : 0.0,
                  duration: PolyglotMotion.fast(context),
                  curve: PolyglotMotion.easeOut,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.bgHover,
                      borderRadius: radius,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      PolyglotIcons.search,
                      size: 12.5,
                      color: widget.active
                          ? colors.accentPrimary
                          : colors.textMuted,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      widget.shortcutLabel,
                      style: PolyglotTypography.monoBadge(
                        widget.active ? colors.accentPrimary : colors.textMuted,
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
    );
  }
}
