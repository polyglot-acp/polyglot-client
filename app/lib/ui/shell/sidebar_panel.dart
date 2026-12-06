import 'package:material_ui/material_ui.dart';

import '../../agents/agent_profile.dart';
import '../../agents/agent_registry.dart';
import '../../services/command_registry.dart';
import '../../session/agent_state_event.dart';
import '../../session/session_controller.dart';
import '../../session/transcript_models.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../design/primitives.dart';
import '../design/provider_icon.dart';

/// Collapsible left Sessions sidebar with calm tonal hierarchy:
/// - `PINNED`, `TODAY`, `EARLIER` sections (zero SQLite dev strings, no `★`)
/// - Row 1: status dot ONLY (hollow ring for cold-restored sessions) + title
/// - Row 2: official provider icon(s) ONLY + relative time (exact model on hover)
final class SidebarPanel extends StatelessWidget {
  const SidebarPanel({
    super.key,
    required this.isOpen,
    required this.sessionManager,
    required this.onNewSession,
    required this.onSelectSession,
    required this.onCloseSession,
    required this.onOpenSettings,
    this.onTogglePinSession,
    this.agentRegistry,
    this.width = expandedWidth,
    this.isResizing = false,
    this.elevatedOverlay = false,
  });

  static const double expandedWidth = 236;
  static const double minWidth = 180;
  static const double maxWidth = 420;

  final bool isOpen;
  final SessionManager sessionManager;
  final VoidCallback onNewSession;
  final ValueChanged<String> onSelectSession;
  final ValueChanged<String> onCloseSession;
  final ValueChanged<String>? onTogglePinSession;
  final VoidCallback onOpenSettings;
  final AgentRegistry? agentRegistry;
  final double width;
  final bool isResizing;
  final bool elevatedOverlay;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ClipRect(
      child: AnimatedContainer(
        duration: isResizing ? Duration.zero : PolyglotMotion.normal(context),
        curve: PolyglotMotion.easeOut,
        width: isOpen ? width : 0,
        child: OverflowBox(
          alignment: Alignment.topRight,
          minWidth: width,
          maxWidth: width,
          child: ExcludeFocus(
            excluding: !isOpen,
            child: IgnorePointer(
              ignoring: !isOpen,
              child: AnimatedOpacity(
                opacity: isOpen ? 1.0 : 0.0,
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                child: Container(
                  width: width,
                  decoration: BoxDecoration(
                    color: colors.bgSubtle,
                    border: Border(
                      right: BorderSide(
                        color: colors.borderSubtle.withValues(alpha: 0.45),
                      ),
                    ),
                    boxShadow: elevatedOverlay
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.28),
                              offset: const Offset(6, 0),
                              blurRadius: 24,
                              spreadRadius: -4,
                            ),
                          ]
                        : null,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 12, 10, 10),
                        child: _NewSessionButton(onTap: onNewSession),
                      ),
                      Expanded(
                        child: ListenableBuilder(
                          listenable: sessionManager,
                          builder: (context, _) {
                            final sessions = sessionManager.sessions;
                            if (sessions.isEmpty) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 14,
                                ),
                                child: Text(
                                  'No sessions yet.',
                                  style: PolyglotTypography.uiLabel(
                                    colors.textMuted,
                                    size: 12,
                                    weight: FontWeight.w400,
                                  ),
                                ),
                              );
                            }

                            final now = DateTime.now();
                            final startOfToday = DateTime(
                              now.year,
                              now.month,
                              now.day,
                            );

                            final pinned = <SessionController>[];
                            final today = <SessionController>[];
                            final earlier = <SessionController>[];
                            for (final controller in sessions) {
                              final st = controller.state;
                              if (st.pinned) {
                                pinned.add(controller);
                              } else {
                                final ts = st.updatedAt ?? st.createdAt ?? now;
                                if (!st.isColdRestored ||
                                    !ts.isBefore(startOfToday)) {
                                  today.add(controller);
                                } else {
                                  earlier.add(controller);
                                }
                              }
                            }

                            return ListView(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              children: [
                                if (pinned.isNotEmpty) ...[
                                  const _SidebarSectionHeader(label: 'PINNED'),
                                  for (final c in pinned) _buildRow(c),
                                ],
                                if (today.isNotEmpty) ...[
                                  const _SidebarSectionHeader(label: 'TODAY'),
                                  for (final c in today) _buildRow(c),
                                ],
                                if (earlier.isNotEmpty) ...[
                                  const _SidebarSectionHeader(label: 'EARLIER'),
                                  for (final c in earlier) _buildRow(c),
                                ],
                              ],
                            );
                          },
                        ),
                      ),
                      SizedBox(
                        height: 38,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          child: _SettingsFooterButton(onTap: onOpenSettings),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRow(SessionController controller) => _SidebarSessionRow(
    controller: controller,
    agentRegistry: agentRegistry,
    isSelected: controller.state.id == sessionManager.activeSessionId,
    onTap: () => onSelectSession(controller.state.id),
    onClose: () => onCloseSession(controller.state.id),
    onTogglePin: onTogglePinSession != null
        ? () => onTogglePinSession!(controller.state.id)
        : null,
  );
}

final class _SidebarSectionHeader extends StatelessWidget {
  const _SidebarSectionHeader({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
    child: Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: PolyglotTypography.monoBadge(
        context.colors.textMuted,
        size: 10,
        weight: FontWeight.w500,
      ),
    ),
  );
}

final class _NewSessionButton extends StatefulWidget {
  const _NewSessionButton({required this.onTap});
  final VoidCallback onTap;

  @override
  State<_NewSessionButton> createState() => _NewSessionButtonState();
}

final class _NewSessionButtonState extends State<_NewSessionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(8);
    return MouseRegion(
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
                  color: colors.bgElevated,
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
                    color: colors.bgHover,
                    borderRadius: radius,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  SizedBox(
                    width: 15,
                    child: Center(
                      child: Icon(
                        PolyglotIcons.newSession,
                        size: 14,
                        color: colors.accentPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'New thread',
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                      ),
                    ),
                  ),
                  Text(
                    DefaultShortcuts.newSession.platformLabel,
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 10.5,
                      weight: FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _SidebarSessionRow extends StatefulWidget {
  const _SidebarSessionRow({
    required this.controller,
    required this.isSelected,
    required this.onTap,
    required this.onClose,
    this.onTogglePin,
    this.agentRegistry,
  });

  final SessionController controller;
  final AgentRegistry? agentRegistry;
  final bool isSelected;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final VoidCallback? onTogglePin;

  @override
  State<_SidebarSessionRow> createState() => _SidebarSessionRowState();
}

final class _SidebarSessionRowState extends State<_SidebarSessionRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(8);
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final state = widget.controller.state;
        final title = state.title ?? _fallbackTitle(state);
        final participants = state.effectiveParticipatingAgentIds;
        final dotColor = switch (state.activityState) {
          AgentActivityState.thinking ||
          AgentActivityState.talking ||
          AgentActivityState.working => colors.accentPrimary,
          AgentActivityState.needsPermission => colors.accentSecondary,
          AgentActivityState.error => colors.statusDanger,
          AgentActivityState.done => colors.statusOk,
          AgentActivityState.idle => colors.textMuted,
        };

        final timeText = _formatRelativeTime(
          state.updatedAt ?? state.createdAt,
          isBusy: state.isBusy,
          needsPermission: state.pendingPermission != null,
        );
        final hoverTip = _buildTooltip(state, participants);

        return Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Tooltip(
            message: hoverTip,
            waitDuration: const Duration(milliseconds: 450),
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
                          color: widget.isSelected
                              ? colors.bgElevated
                              : Colors.transparent,
                          borderRadius: radius,
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: AnimatedOpacity(
                        opacity: _hovered && !widget.isSelected ? 1.0 : 0.0,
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
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 7.5,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Left slot: process status dot ONLY (hollow ring when cold!)
                          SizedBox(
                            width: 14,
                            height: 17,
                            child: Center(
                              child: state.isColdRestored && !state.isBusy
                                  ? Container(
                                      width: 6.5,
                                      height: 6.5,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: colors.textMuted.withValues(
                                            alpha: 0.72,
                                          ),
                                          width: 1.2,
                                        ),
                                      ),
                                    )
                                  : StatusDot(
                                      color: dotColor,
                                      size: 6.5,
                                      pulsing: state.isBusy,
                                    ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: PolyglotTypography.uiLabel(
                                    widget.isSelected
                                        ? colors.textPrimary
                                        : colors.textSecondary,
                                    size: 12,
                                    weight: widget.isSelected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                // Row 2: official provider icon(s) ONLY + time/status
                                Row(
                                  children: [
                                    for (final aid in participants.take(3)) ...[
                                      ProviderIcon(
                                        kind: _providerKindFor(aid),
                                        size: 10.5,
                                        color: colors.textMuted,
                                      ),
                                      const SizedBox(width: 4),
                                    ],
                                    if (participants.length > 3) ...[
                                      Text(
                                        '+${participants.length - 3}',
                                        style: PolyglotTypography.mono(
                                          colors.textMuted,
                                          size: 9.5,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                    ],
                                    Expanded(
                                      child: Text(
                                        '· $timeText',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: PolyglotTypography.mono(
                                          state.pendingPermission != null
                                              ? colors.accentSecondary
                                              : colors.textMuted,
                                          size: 10,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          if (_hovered) ...[
                            if (widget.onTogglePin != null)
                              GestureDetector(
                                onTap: widget.onTogglePin,
                                child: Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: Icon(
                                    state.pinned
                                        ? Icons.push_pin_rounded
                                        : Icons.push_pin_outlined,
                                    size: 12.5,
                                    color: state.pinned
                                        ? colors.accentSecondary
                                        : colors.textMuted,
                                  ),
                                ),
                              ),
                            GestureDetector(
                              onTap: widget.onClose,
                              child: Padding(
                                padding: const EdgeInsets.only(left: 4),
                                child: Icon(
                                  PolyglotIcons.close,
                                  size: 13,
                                  color: colors.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  AgentProviderKind _providerKindFor(String agentId) {
    final adapter = widget.agentRegistry?.adapterById(agentId);
    if (adapter != null) return adapter.providerKind;
    return AgentProviderKind.fromWire(agentId);
  }

  String _buildTooltip(SessionSnapshot state, List<String> participants) {
    final names = participants
        .map(
          (id) =>
              widget.agentRegistry?.adapterById(id)?.name ??
              switch (id) {
                'codex' => 'Codex',
                'grok' => 'Grok',
                'agy' => 'Antigravity',
                _ => id,
              },
        )
        .join(' + ');
    final model = state.currentModelLabel;
    if (model != null && model.isNotEmpty) {
      return '$names · $model';
    }
    return names;
  }

  String _fallbackTitle(SessionSnapshot state) {
    for (final entry in state.entries) {
      if (entry is UserPromptEntry) {
        return entry.text.replaceAll('\n', ' ');
      }
    }
    return 'New thread';
  }

  String _formatRelativeTime(
    DateTime? ts, {
    required bool isBusy,
    required bool needsPermission,
  }) {
    if (needsPermission) return 'approval';
    if (isBusy) return 'working';
    if (ts == null) return 'now';
    final diff = DateTime.now().difference(ts);
    if (diff.inMinutes < 1) return 'now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    if (diff.inDays == 1) return 'Yesterday';
    return '${diff.inDays}d';
  }
}

final class _SettingsFooterButton extends StatefulWidget {
  const _SettingsFooterButton({required this.onTap});
  final VoidCallback onTap;

  @override
  State<_SettingsFooterButton> createState() => _SettingsFooterButtonState();
}

final class _SettingsFooterButtonState extends State<_SettingsFooterButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(7);
    return MouseRegion(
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
              child: AnimatedOpacity(
                opacity: _hovered ? 1.0 : 0.0,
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
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: [
                  SizedBox(
                    width: 15,
                    child: Center(
                      child: Icon(
                        PolyglotIcons.settings,
                        size: 15,
                        color: _hovered
                            ? colors.textPrimary
                            : colors.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Settings',
                    style: PolyglotTypography.uiLabel(
                      _hovered ? colors.textPrimary : colors.textSecondary,
                      size: 12.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
