import 'package:material_ui/material_ui.dart';

import '../model/chat_view_models.dart';
import 'lunar_phase_icon.dart';
import 'theme/yingzao_theme.dart';

/// Top-edge floating micro-HUD replacing any thick top bar (`S04`).
///
/// Key invariants:
/// - Top gradient fade is wrapped in [IgnorePointer] so scrolled prose never
///   loses pointer or text-selection events.
/// - The workspace / session anchor pill is mathematically centered over the
///   chat canvas with symmetric horizontal clearance for the left sidebar
///   toggle and right menu pill.
/// - Opaque elevated pill fills prevent underlying prose from bleeding through.
class FloatingTopHud extends StatelessWidget {
  const FloatingTopHud({
    super.key,
    required this.state,
    required this.onToggleSidebar,
    required this.onToggleTheme,
    this.onChangeBlankWorkspace,
    this.onRenameActiveSession,
  });

  final ChatViewState state;
  final VoidCallback onToggleSidebar;
  final VoidCallback onToggleTheme;
  final VoidCallback? onChangeBlankWorkspace;
  final VoidCallback? onRenameActiveSession;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final isBusy =
        state.status == ChatSessionStatus.running ||
        state.status == ChatSessionStatus.opening;
    final statusDotColor = switch (state.status) {
      ChatSessionStatus.running || ChatSessionStatus.opening => palette.accent,
      ChatSessionStatus.awaitingHook => palette.warning,
      ChatSessionStatus.error || ChatSessionStatus.unknown => palette.danger,
      _ => state.engineConnected ? palette.ok : palette.textMuted,
    };

    return Stack(
      children: <Widget>[
        // Soft top-edge fade strictly non-interactive (IgnorePointer).
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: 50,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    palette.canvas,
                    palette.canvas.withValues(alpha: 0.78),
                    palette.canvas.withValues(alpha: 0.0),
                  ],
                  stops: const <double>[0.0, 0.54, 1.0],
                ),
              ),
            ),
          ),
        ),

        // Left pill: sidebar toggle.
        Positioned(
          left: 14,
          top: 10,
          child: _HudPill(
            padding: const EdgeInsets.all(2),
            child: Tooltip(
              message: state.sidebarCollapsed
                  ? 'Show sidebar (Ctrl+B)'
                  : 'Hide sidebar (Ctrl+B)',
              child: InkWell(
                onTap: onToggleSidebar,
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  width: 26,
                  height: 26,
                  child: Center(
                    child: Icon(
                      state.sidebarCollapsed
                          ? Icons.menu_rounded
                          : Icons.view_sidebar_outlined,
                      size: 15,
                      color: palette.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),

        // Center pill: mathematically centered over the chat area with
        // symmetric side margins so long titles elide without overlapping pills.
        Positioned(
          left: 56,
          right: 56,
          top: 10,
          child: Center(
            child: _HudPill(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  YingzaoStatusDot(
                    color: statusDotColor,
                    size: 6.5,
                    pulsing: isBusy,
                  ),
                  const SizedBox(width: 8),
                  Tooltip(
                    message: state.workspacePath.isEmpty
                        ? 'No workspace selected'
                        : '${state.workspacePath}${state.isBlankDraft ? ' (click to change)' : ''}',
                    child: InkWell(
                      onTap: state.isBlankDraft ? onChangeBlankWorkspace : null,
                      borderRadius: BorderRadius.circular(5),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 3,
                          vertical: 2,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: <Widget>[
                            Icon(
                              Icons.folder_outlined,
                              size: 13,
                              color: palette.textMuted,
                            ),
                            const SizedBox(width: 5),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 160),
                              child: Text(
                                state.workspaceShortName.isEmpty
                                    ? 'workspace'
                                    : state.workspaceShortName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: palette.monoStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  color: state.isBlankDraft
                                      ? palette.textPrimary
                                      : palette.textSecondary,
                                  height: 1.15,
                                ),
                              ),
                            ),
                            if (state.isBlankDraft) ...<Widget>[
                              const SizedBox(width: 2),
                              Icon(
                                Icons.unfold_more_rounded,
                                size: 13,
                                color: palette.textMuted,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (!state.isBlankDraft &&
                      state.activeTitle.isNotEmpty) ...<Widget>[
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: Text(
                        '/',
                        style: palette.monoStyle(
                          fontSize: 11,
                          color: palette.textMuted,
                          height: 1.15,
                        ),
                      ),
                    ),
                    Flexible(
                      child: Tooltip(
                        message: 'Click to rename session',
                        child: InkWell(
                          onTap: onRenameActiveSession,
                          borderRadius: BorderRadius.circular(5),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 3,
                              vertical: 2,
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 260),
                              child: Text(
                                state.activeTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: palette.uiLabelStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: palette.textPrimary,
                                  height: 1.15,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  YingzaoProviderMark(
                    providerId: state.activeProviderId,
                    size: 13,
                  ),
                ],
              ),
            ),
          ),
        ),

        // Right pill: compact window / appearance menu.
        Positioned(
          right: 14,
          top: 10,
          child: _HudPill(
            padding: const EdgeInsets.all(2),
            child: _HudOverflowMenu(
              themeMode: state.themeMode,
              onToggleTheme: onToggleTheme,
            ),
          ),
        ),
      ],
    );
  }
}

class _HudPill extends StatelessWidget {
  const _HudPill({
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.hudGlassBg,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: palette.hairline),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: palette.isDark
                ? const Color(0x3D000000)
                : const Color(0x12181B22),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

class _HudOverflowMenu extends StatelessWidget {
  const _HudOverflowMenu({
    required this.themeMode,
    required this.onToggleTheme,
  });

  final YingzaoThemeMode themeMode;
  final VoidCallback onToggleTheme;

  void _showLunarPreviewDialog(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (ctx) => const _LunarDialPreviewDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final isDark = themeMode == YingzaoThemeMode.dark;

    return PopupMenuButton<String>(
      tooltip: 'Window & appearance',
      color: palette.elevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(9),
        side: BorderSide(color: palette.hairline),
      ),
      offset: const Offset(0, 34),
      onSelected: (value) {
        if (value == 'theme') {
          onToggleTheme();
        } else if (value == 'lunar') {
          _showLunarPreviewDialog(context);
        }
      },
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          value: 'theme',
          height: 36,
          child: Row(
            children: <Widget>[
              Icon(
                isDark ? Icons.wb_sunny_outlined : Icons.dark_mode_outlined,
                size: 15,
                color: palette.textSecondary,
              ),
              const SizedBox(width: 9),
              Text(
                isDark
                    ? 'Switch to Flight Manual (Light)'
                    : 'Switch to Deep Field (Dark)',
                style: palette.uiLabelStyle(fontSize: 12.5),
              ),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'lunar',
          height: 36,
          child: Row(
            children: <Widget>[
              const LunarPhaseIcon(phase: 0.78, size: 15),
              const SizedBox(width: 9),
              Text(
                'Inspect Lunar Effort Dial (K04)',
                style: palette.uiLabelStyle(fontSize: 12.5),
              ),
            ],
          ),
        ),
      ],
      child: SizedBox(
        width: 26,
        height: 26,
        child: Center(
          child: Icon(
            Icons.more_horiz_rounded,
            size: 16,
            color: palette.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// Interactive astronomy dial preview so the user can inspect `LunarPhaseIcon`
/// phase transitions honestly before Batch 2 wires live CLI effort controls.
class _LunarDialPreviewDialog extends StatefulWidget {
  const _LunarDialPreviewDialog();

  @override
  State<_LunarDialPreviewDialog> createState() =>
      _LunarDialPreviewDialogState();
}

class _LunarDialPreviewDialogState extends State<_LunarDialPreviewDialog> {
  static const List<(String, double)> _kPhases = <(String, double)>[
    ('Low', 0.22),
    ('Medium', 0.50),
    ('High', 0.78),
    ('XHigh', 1.00),
  ];

  int _selectedIndex = 2;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final current = _kPhases[_selectedIndex];

    return AlertDialog(
      backgroundColor: palette.elevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.hairline),
      ),
      title: Text(
        'Lunar Effort Dial · K04',
        style: palette.editorialStyle(fontSize: 18),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const SizedBox(height: 6),
          LunarPhaseIcon(phase: current.$2, size: 48),
          const SizedBox(height: 12),
          Text(
            current.$1,
            style: palette.monoStyle(fontSize: 13, color: palette.textPrimary),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            children: List<Widget>.generate(_kPhases.length, (i) {
              final item = _kPhases[i];
              final active = i == _selectedIndex;
              return ChoiceChip(
                selected: active,
                onSelected: (_) => setState(() => _selectedIndex = i),
                avatar: LunarPhaseIcon(phase: item.$2, size: 15),
                label: Text(
                  item.$1,
                  style: palette.monoStyle(fontSize: 11.5),
                ),
              );
            }),
          ),
          const SizedBox(height: 12),
          Text(
            'Visual instrument preview · connects to live CLI effort in Batch 2',
            textAlign: TextAlign.center,
            style: palette.monoStyle(fontSize: 10.5, color: palette.textMuted),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
