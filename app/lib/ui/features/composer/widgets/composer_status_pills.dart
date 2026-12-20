import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../../../infra/hub_protocol.dart';
import '../../../../l10n/l10n.dart';
import '../../../../session/slash_command_catalog.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../../../design/provider_icon.dart';
import '../../transcript/markdown_view.dart';
import '../controllers/composer_popover_coordinator.dart';
import 'composer_menu_primitives.dart';

/// Focus-mode expand icon trigger shown in the composer toolbar.
final class ComposerFocusModeButton extends StatelessWidget {
  const ComposerFocusModeButton({
    super.key,
    required this.text,
    required this.focusDialogOpen,
    required this.onTap,
  });

  final String text;
  final bool focusDialogOpen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isLongDraft = text.length >= 220 || '\n'.allMatches(text).length >= 3;
    final shortcut = Platform.isMacOS ? '⌘⇧E' : 'Ctrl+Shift+E';
    final tooltip = l10n.composerFocusModeExpandTooltip(shortcut);
    return Semantics(
      button: true,
      label: l10n.composerFocusModeLabel,
      child: ComposerGhostInlineTrigger(
        onTap: onTap,
        tooltip: tooltip,
        restingBackground: focusDialogOpen
            ? colors.bgAccentSubtle
            : (isLongDraft ? colors.bgHover.withValues(alpha: 0.72) : null),
        padding: const EdgeInsets.all(5),
        child: Icon(
          Icons.open_in_full_rounded,
          size: 13.5,
          color: focusDialogOpen
              ? colors.accentPrimary
              : (isLongDraft ? colors.textPrimary : colors.textSecondary),
        ),
      ),
    );
  }
}

/// Multi-agent broadcast / fork drawer toggle button rendered in the composer toolbar.
final class ComposerBroadcastToggleButton extends StatelessWidget {
  const ComposerBroadcastToggleButton({
    super.key,
    required this.broadcastMode,
    required this.hasPendingFork,
    required this.activeCount,
    required this.onTap,
  });

  final bool broadcastMode;
  final bool hasPendingFork;
  final int activeCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isExpanded = broadcastMode || hasPendingFork;
    return Semantics(
      button: true,
      label: l10n.composerBroadcastTitle,
      child: ComposerGhostInlineTrigger(
        key: const ValueKey<String>('composer-broadcast-toggle'),
        onTap: onTap,
        tooltip: broadcastMode
            ? l10n.composerBroadcastExitTooltip
            : l10n.composerBroadcastTooltip,
        restingBackground: isExpanded ? colors.bgAccentSubtle : null,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ForkBranchGlyph(
              size: 13,
              color: isExpanded ? colors.accentPrimary : colors.textSecondary,
            ),
            if (isExpanded && activeCount > 0) ...[
              const SizedBox(width: 4),
              Text(
                '$activeCount',
                style: PolyglotTypography.monoBadge(
                  colors.accentPrimary,
                  size: 10.5,
                  weight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Compact `Write | Preview` Markdown toggle chip shown when draft contains Markdown.
final class ComposerMarkdownPreviewToggle extends StatelessWidget {
  const ComposerMarkdownPreviewToggle({
    super.key,
    required this.isPreviewMode,
    required this.onToggle,
  });

  final bool isPreviewMode;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    return Tooltip(
      message: isPreviewMode
          ? l10n.composerReturnToEditorTooltip
          : l10n.composerPreviewMarkdownTooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onToggle,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: isPreviewMode
                  ? colors.bgAccentSubtle
                  : colors.bgHover.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isPreviewMode ? PolyglotIcons.edit : PolyglotIcons.read,
                  size: 12,
                  color: isPreviewMode
                      ? colors.accentPrimary
                      : colors.textSecondary,
                ),
                const SizedBox(width: 4),
                Text(
                  isPreviewMode
                      ? l10n.composerWriteTab
                      : l10n.composerPreviewTab,
                  style: PolyglotTypography.uiLabel(
                    isPreviewMode
                        ? colors.accentPrimary
                        : colors.textSecondary,
                    size: 11,
                    weight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Focusable Markdown preview pane replacing the raw input field while previewing.
final class ComposerMarkdownDraftPreview extends StatelessWidget {
  const ComposerMarkdownDraftPreview({
    super.key,
    required this.focusNode,
    required this.onKeyEvent,
    required this.text,
    required this.workspacePath,
    required this.minHeight,
    required this.maxHeight,
  });

  final FocusNode focusNode;
  final FocusOnKeyEventCallback onKeyEvent;
  final String text;
  final String? workspacePath;
  final double minHeight;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Focus(
      focusNode: focusNode,
      onKeyEvent: onKeyEvent,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: focusNode.requestFocus,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: minHeight,
            maxHeight: maxHeight,
          ),
          child: SingleChildScrollView(
            child: text.trim().isEmpty
                ? Text(
                    context.l10n.composerNothingToPreview,
                    style: PolyglotTypography.body(
                      colors.textMuted,
                      size: 13.5,
                    ),
                  )
                : PolyglotMarkdownView(
                    data: text,
                    workspacePath: workspacePath,
                    selectable: false,
                  ),
          ),
        ),
      ),
    );
  }
}

/// Hero-mode remote target uplink indicator pill with click-to-switch and exit.
final class ComposerRemoteUplinkPill extends StatelessWidget {
  const ComposerRemoteUplinkPill({
    super.key,
    required this.node,
    required this.onOpenWorkspaceMenu,
    required this.onExitRemote,
  });

  final HubNodeInfo node;
  final VoidCallback onOpenWorkspaceMenu;
  final VoidCallback onExitRemote;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final accent = composerDeepSpaceAccent(context);
    final badgeBg = accent.withValues(alpha: context.isDark ? 0.16 : 0.11);
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        children: [
          Flexible(
            child: Tooltip(
              message: l10n.composerTargetDeviceTooltip,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: const ValueKey<String>('composer-remote-uplink-pill'),
                  behavior: HitTestBehavior.opaque,
                  onTap: onOpenWorkspaceMenu,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(8, 3.5, 8, 3.5),
                    decoration: BoxDecoration(
                      color: badgeBg,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(color: accent.withValues(alpha: 0.36)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.satellite_alt_rounded,
                          size: 12.5,
                          color: accent,
                        ),
                        const SizedBox(width: 5.5),
                        Text(
                          l10n.composerRemoteUplinkPill(node.name),
                          style: PolyglotTypography.mono(
                            accent,
                            size: 11,
                            weight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            l10n.composerRemoteUplinkSubtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 11,
                              weight: FontWeight.w400,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Tooltip(
            message: l10n.composerExitRemoteTooltip,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: const ValueKey<String>('composer-remote-uplink-exit'),
                behavior: HitTestBehavior.opaque,
                onTap: onExitRemote,
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: Icon(
                    PolyglotIcons.close,
                    size: 12.5,
                    color: colors.textMuted,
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

/// Inline `!` (agent-aware) / `!!` (local-only private) shell mode pill.
final class ComposerShellModePill extends StatelessWidget {
  const ComposerShellModePill({
    super.key,
    required this.mode,
    required this.remoteShellTargetLabel,
    required this.onToggleMode,
    required this.onExitShell,
  });

  final ComposerShellMode mode;
  final String? remoteShellTargetLabel;
  final VoidCallback onToggleMode;
  final VoidCallback onExitShell;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isLocalOnly = mode == ComposerShellMode.localOnly;
    final remoteLabel = remoteShellTargetLabel?.trim();
    final isRemoteShell = remoteLabel != null && remoteLabel.isNotEmpty;
    final accent = isRemoteShell
        ? composerDeepSpaceAccent(context)
        : (isLocalOnly ? colors.accentSecondary : colors.accentPrimary);
    final badgeBg = accent.withValues(alpha: context.isDark ? 0.16 : 0.12);
    final label = isLocalOnly
        ? l10n.composerLocalShellPill
        : l10n.composerSharedShellPill;
    final subtitle = isRemoteShell
        ? '$remoteLabel · ${isLocalOnly ? l10n.composerLocalShellSubtitle : l10n.composerSharedShellSubtitle}'
        : (isLocalOnly
              ? l10n.composerLocalShellSubtitle
              : l10n.composerSharedShellSubtitle);
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        children: [
          Flexible(
            child: Tooltip(
              message: isLocalOnly
                  ? l10n.composerSwitchToSharedShellTooltip
                  : l10n.composerSwitchToLocalShellTooltip,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: const ValueKey<String>('composer-shell-mode-pill'),
                  behavior: HitTestBehavior.opaque,
                  onTap: onToggleMode,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(8, 3.5, 8, 3.5),
                    decoration: BoxDecoration(
                      color: badgeBg,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(color: accent.withValues(alpha: 0.35)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isRemoteShell
                              ? Icons.satellite_alt_rounded
                              : (isLocalOnly
                                    ? Icons.visibility_off_outlined
                                    : Icons.terminal_rounded),
                          size: 13,
                          color: accent,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          label,
                          style: PolyglotTypography.mono(
                            accent,
                            size: 11,
                            weight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 11,
                              weight: FontWeight.w400,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Tooltip(
            message: l10n.composerExitShellTooltip,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: const ValueKey<String>('composer-shell-mode-exit'),
                behavior: HitTestBehavior.opaque,
                onTap: onExitShell,
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: Icon(
                    PolyglotIcons.close,
                    size: 12.5,
                    color: colors.textMuted,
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

/// Active workflow mode pill (`/goal`, `/plan`, `/browser`, `/schedule`, etc.).
final class ComposerWorkflowModePill extends StatelessWidget {
  const ComposerWorkflowModePill({
    super.key,
    required this.mode,
    required this.onClear,
  });

  final ComposerWorkflowMode mode;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final icon = switch (mode) {
      ComposerWorkflowMode.goal => Icons.flag_outlined,
      ComposerWorkflowMode.plan => PolyglotIcons.plan,
      ComposerWorkflowMode.browser => Icons.language_rounded,
      ComposerWorkflowMode.schedule => Icons.schedule_rounded,
      ComposerWorkflowMode.teamwork => Icons.groups_outlined,
      ComposerWorkflowMode.boost => PolyglotIcons.spark,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Container(
          padding: const EdgeInsets.fromLTRB(8, 3.5, 6, 3.5),
          decoration: BoxDecoration(
            color: colors.bgAccentSubtle,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: colors.accentPrimary),
              const SizedBox(width: 5),
              Text(
                mode.label,
                style: PolyglotTypography.uiLabel(
                  colors.accentPrimary,
                  size: 11,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  mode.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 11,
                    weight: FontWeight.w400,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: context.l10n.composerExitModeTooltip(mode.label),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onClear,
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        PolyglotIcons.close,
                        size: 12,
                        color: colors.textMuted,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
