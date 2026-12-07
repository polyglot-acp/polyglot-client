import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/command_registry.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../../design/shortcut_key_bridge.dart';
import 'settings_primitives.dart';

/// Registration health reported by the global Quick-Prompt hotkey controller.
enum QuickPromptHotkeyHealth { active, disabled, unsupported, conflict }

/// Dedicated `Settings → Shortcuts` tab combining:
/// - **M4-G Quick-Prompt global hotkey** controls (enable toggle, chord
///   recorder, live registration status badge, default target mode, test open)
/// - **M4-F In-app keyboard shortcuts** editor with search filter, live
///   click-to-record chord capture, conflict warning + 1-click reassign,
///   per-command reset, and Reset all.
final class ShortcutsSettingsTab extends StatefulWidget {
  const ShortcutsSettingsTab({
    super.key,
    required this.settingsService,
    required this.commandRegistry,
    this.quickPromptHealth = QuickPromptHotkeyHealth.disabled,
    this.onOpenQuickPrompt,
  });

  final SettingsService settingsService;
  final CommandRegistry commandRegistry;
  final QuickPromptHotkeyHealth quickPromptHealth;
  final VoidCallback? onOpenQuickPrompt;

  @override
  State<ShortcutsSettingsTab> createState() => _ShortcutsSettingsTabState();
}

final class _ShortcutsSettingsTabState extends State<ShortcutsSettingsTab> {
  static const String _globalHotkeyRecordingId = '__global.quick_prompt__';

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _recorderFocusNode = FocusNode(
    debugLabel: 'shortcut-recorder',
  );

  String? _recordingTargetId;
  _PendingShortcutConflict? _pendingConflict;
  late Listenable _mergedListenable;

  @override
  void initState() {
    super.initState();
    _mergedListenable = Listenable.merge([
      widget.settingsService,
      widget.commandRegistry,
    ]);
  }

  @override
  void didUpdateWidget(covariant ShortcutsSettingsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settingsService != widget.settingsService ||
        oldWidget.commandRegistry != widget.commandRegistry) {
      _mergedListenable = Listenable.merge([
        widget.settingsService,
        widget.commandRegistry,
      ]);
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _recorderFocusNode.dispose();
    super.dispose();
  }

  void _startRecording(String targetId) {
    setState(() {
      _recordingTargetId = targetId;
      _pendingConflict = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _recorderFocusNode.requestFocus();
    });
  }

  void _stopRecording() {
    if (_recordingTargetId == null) return;
    setState(() => _recordingTargetId = null);
  }

  KeyEventResult _handleRecorderKeyEvent(FocusNode node, KeyEvent event) {
    final targetId = _recordingTargetId;
    if (targetId == null) return KeyEventResult.ignored;
    if (event is! KeyDownEvent) return KeyEventResult.handled;

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      setState(() {
        _recordingTargetId = null;
        _pendingConflict = null;
      });
      return KeyEventResult.handled;
    }

    if (ShortcutKeyBridge.isModifierOnlyKey(event.logicalKey)) {
      return KeyEventResult.handled;
    }

    // Allow Backspace/Delete without modifiers to clear an in-app shortcut.
    if (targetId != _globalHotkeyRecordingId &&
        (event.logicalKey == LogicalKeyboardKey.backspace ||
            event.logicalKey == LogicalKeyboardKey.delete) &&
        !HardwareKeyboard.instance.isControlPressed &&
        !HardwareKeyboard.instance.isMetaPressed &&
        !HardwareKeyboard.instance.isAltPressed &&
        !HardwareKeyboard.instance.isShiftPressed) {
      final cmd = widget.commandRegistry.byId(targetId);
      setState(() {
        _recordingTargetId = null;
        _pendingConflict = null;
      });
      unawaited(
        widget.settingsService.setCustomShortcut(
          targetId,
          null,
          defaultShortcut: cmd?.shortcut,
        ),
      );
      return KeyEventResult.handled;
    }

    final captured = ShortcutKeyBridge.descriptorFromKeyEvent(
      event,
      requireNonShiftModifier: true,
    );
    if (captured == null) {
      return KeyEventResult.handled;
    }

    if (targetId == _globalHotkeyRecordingId) {
      setState(() {
        _recordingTargetId = null;
        _pendingConflict = null;
      });
      unawaited(widget.settingsService.setQuickPromptHotkey(captured));
      return KeyEventResult.handled;
    }

    final conflict = widget.commandRegistry.findConflict(
      captured,
      excludingCommandId: targetId,
    );
    if (conflict != null) {
      setState(() {
        _recordingTargetId = null;
        _pendingConflict = _PendingShortcutConflict(
          targetCommandId: targetId,
          conflictingCommand: conflict,
          candidate: captured,
        );
      });
      return KeyEventResult.handled;
    }

    final cmd = widget.commandRegistry.byId(targetId);
    setState(() {
      _recordingTargetId = null;
      _pendingConflict = null;
    });
    unawaited(
      widget.settingsService.setCustomShortcut(
        targetId,
        captured,
        defaultShortcut: cmd?.shortcut,
      ),
    );
    return KeyEventResult.handled;
  }

  void _confirmConflictReassign() {
    final conflict = _pendingConflict;
    if (conflict == null) return;
    final cmd = widget.commandRegistry.byId(conflict.targetCommandId);
    setState(() => _pendingConflict = null);
    unawaited(
      widget.settingsService.setCustomShortcut(
        conflict.targetCommandId,
        conflict.candidate,
        defaultShortcut: cmd?.shortcut,
        clearConflictCommandId: conflict.conflictingCommand.id,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;

    return Focus(
      focusNode: _recorderFocusNode,
      onKeyEvent: _handleRecorderKeyEvent,
      child: ListenableBuilder(
        listenable: _mergedListenable,
        builder: (context, _) {
          final settings = widget.settingsService.settings;
          final query = _searchController.text.trim().toLowerCase();
          final allCommands = widget.commandRegistry.rebindableCommands;
          final filtered = query.isEmpty
              ? allCommands
              : allCommands
                    .where((cmd) {
                      final eff = widget.commandRegistry.effectiveShortcutFor(
                        cmd,
                      );
                      final hay =
                          '${cmd.category} ${cmd.title} ${cmd.searchAliases ?? ''} '
                                  '${eff?.platformLabel ?? ''}'
                              .toLowerCase();
                      return hay.contains(query);
                    })
                    .toList(growable: false);

          final grouped = <String, List<AppCommand>>{};
          for (final cmd in filtered) {
            grouped.putIfAbsent(cmd.category, () => <AppCommand>[]).add(cmd);
          }

          final hasAnyCustom = settings.customShortcuts.isNotEmpty;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // ── M4-G Quick-Prompt Global Hotkey Card ─────────────────────
              _buildQuickPromptSection(colors, l10n, settings),
              const SizedBox(height: 20),

              // ── M4-F In-App Keyboard Shortcuts Header & Filter ───────────
              Row(
                children: [
                  Text(
                    l10n.shortcutsInAppHeading,
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 10.5,
                      weight: FontWeight.w600,
                    ).copyWith(letterSpacing: 0.7),
                  ),
                  const Spacer(),
                  if (hasAnyCustom)
                    SettingsButton(
                      label: l10n.shortcutsResetAll,
                      variant: SettingsButtonVariant.quiet,
                      compact: true,
                      onTap: () {
                        setState(() {
                          _recordingTargetId = null;
                          _pendingConflict = null;
                        });
                        unawaited(
                          widget.settingsService.resetAllCustomShortcuts(),
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(height: 8),
              SettingsTextField(
                controller: _searchController,
                leadingIcon: PolyglotIcons.search,
                hintText: l10n.shortcutsSearchHint,
                showClear: true,
                onTap: _stopRecording,
                onChanged: (_) => setState(() {}),
              ),
              if (_recordingTargetId != null) ...[
                const SizedBox(height: 8),
                Text(
                  l10n.shortcutsRecorderHint,
                  style: PolyglotTypography.uiLabel(
                    colors.accentPrimary,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ],
              if (_pendingConflict != null) ...[
                const SizedBox(height: 10),
                _ConflictWarningBanner(
                  conflict: _pendingConflict!,
                  onReassign: _confirmConflictReassign,
                  onCancel: () => setState(() => _pendingConflict = null),
                ),
              ],
              const SizedBox(height: 12),
              if (grouped.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  child: Center(
                    child: Text(
                      l10n.shortcutsNoResults,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 12,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ),
                )
              else
                for (final entry in grouped.entries) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 6),
                    child: Text(
                      entry.key.toUpperCase(),
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 9.5,
                      ),
                    ),
                  ),
                  Container(
                    decoration: BoxDecoration(
                      color: colors.bgElevated,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < entry.value.length; i++) ...[
                          if (i > 0)
                            Divider(
                              height: 1,
                              thickness: 1,
                              color: colors.borderSubtle.withValues(
                                alpha: 0.45,
                              ),
                            ),
                          _ShortcutCommandRow(
                            command: entry.value[i],
                            effectiveShortcut: widget.commandRegistry
                                .effectiveShortcutFor(entry.value[i]),
                            isCustomized: widget.commandRegistry.isCustomized(
                              entry.value[i].id,
                            ),
                            isRecording:
                                _recordingTargetId == entry.value[i].id,
                            onStartRecord: () =>
                                _startRecording(entry.value[i].id),
                            onReset: () {
                              setState(() => _pendingConflict = null);
                              unawaited(
                                widget.settingsService.resetCustomShortcut(
                                  entry.value[i].id,
                                ),
                              );
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
            ],
          );
        },
      ),
    );
  }

  Widget _buildQuickPromptSection(
    PolyglotColors colors,
    AppLocalizations l10n,
    AppSettings settings,
  ) {
    final isRecordingGlobal = _recordingTargetId == _globalHotkeyRecordingId;
    final isCustomGlobal =
        settings.quickPromptHotkey != DefaultShortcuts.quickPrompt;

    final (statusLabel, statusColor) = switch (widget.quickPromptHealth) {
      QuickPromptHotkeyHealth.active => (
        l10n.shortcutsQuickPromptStatusActive,
        colors.statusOk,
      ),
      QuickPromptHotkeyHealth.disabled => (
        l10n.shortcutsQuickPromptStatusDisabled,
        colors.textMuted,
      ),
      QuickPromptHotkeyHealth.unsupported => (
        l10n.shortcutsQuickPromptStatusUnsupported,
        colors.textMuted,
      ),
      QuickPromptHotkeyHealth.conflict => (
        l10n.shortcutsQuickPromptStatusConflict,
        colors.statusDanger,
      ),
    };

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                l10n.shortcutsGlobalHeading,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 10.5,
                  weight: FontWeight.w600,
                ).copyWith(letterSpacing: 0.7),
              ),
              const SizedBox(width: 8),
              StatusDot(color: statusColor, size: 6),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  statusLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    statusColor,
                    size: 10.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
              if (widget.onOpenQuickPrompt != null) ...[
                const SizedBox(width: 8),
                SettingsButton(
                  label: l10n.shortcutsQuickPromptTestOpen,
                  variant: SettingsButtonVariant.secondary,
                  compact: true,
                  onTap: () {
                    Navigator.of(context).pop();
                    widget.onOpenQuickPrompt!();
                  },
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.shortcutsQuickPromptEnableTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.shortcutsQuickPromptEnableSubtitle,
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
              SettingsToggleSwitch(
                value: settings.quickPromptEnabled,
                onChanged: (next) => unawaited(
                  widget.settingsService.setQuickPromptEnabled(next),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.shortcutsQuickPromptHotkeyLabel,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 12,
                  ),
                ),
              ),
              _ShortcutKeyPill(
                label: isRecordingGlobal
                    ? l10n.shortcutsRecordPrompt
                    : settings.quickPromptHotkey.platformLabel,
                recording: isRecordingGlobal,
                unbound: false,
                tooltip: l10n.shortcutsClickToRecord,
                onTap: () => _startRecording(_globalHotkeyRecordingId),
              ),
              if (isCustomGlobal) ...[
                const SizedBox(width: 6),
                PolyglotIconButton(
                  icon: Icons.restart_alt_rounded,
                  tooltip: l10n.shortcutsResetOne,
                  size: 14,
                  padding: const EdgeInsets.all(4),
                  onPressed: () =>
                      unawaited(widget.settingsService.resetQuickPromptHotkey()),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.shortcutsQuickPromptTargetLabel,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 12,
                  ),
                ),
              ),
              SettingsSegmentedControl<QuickPromptTargetMode>(
                value: settings.quickPromptTargetMode,
                items: [
                  (
                    QuickPromptTargetMode.recentSession,
                    l10n.shortcutsQuickPromptTargetRecent,
                  ),
                  (
                    QuickPromptTargetMode.newGeneral,
                    l10n.shortcutsQuickPromptTargetGeneral,
                  ),
                ],
                onChanged: (mode) => unawaited(
                  widget.settingsService.setQuickPromptTargetMode(mode),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

final class _PendingShortcutConflict {
  const _PendingShortcutConflict({
    required this.targetCommandId,
    required this.conflictingCommand,
    required this.candidate,
  });

  final String targetCommandId;
  final AppCommand conflictingCommand;
  final ShortcutDescriptor candidate;
}

final class _ConflictWarningBanner extends StatelessWidget {
  const _ConflictWarningBanner({
    required this.conflict,
    required this.onReassign,
    required this.onCancel,
  });

  final _PendingShortcutConflict conflict;
  final VoidCallback onReassign;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: colors.statusDanger.withValues(
          alpha: context.isDark ? 0.14 : 0.09,
        ),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: colors.statusDanger.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(
            Icons.warning_amber_rounded,
            size: 15,
            color: colors.statusDanger,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${conflict.candidate.platformLabel} — '
              '${l10n.shortcutsConflictWarning(conflict.conflictingCommand.title)}',
              style: PolyglotTypography.uiLabel(
                colors.textPrimary,
                size: 11.5,
                weight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          SettingsButton(
            label: l10n.commonCancel,
            variant: SettingsButtonVariant.quiet,
            compact: true,
            onTap: onCancel,
          ),
          const SizedBox(width: 6),
          SettingsButton(
            label: l10n.shortcutsConflictReassign,
            variant: SettingsButtonVariant.primary,
            compact: true,
            onTap: onReassign,
          ),
        ],
      ),
    );
  }
}

final class _ShortcutCommandRow extends StatelessWidget {
  const _ShortcutCommandRow({
    required this.command,
    required this.effectiveShortcut,
    required this.isCustomized,
    required this.isRecording,
    required this.onStartRecord,
    required this.onReset,
  });

  final AppCommand command;
  final ShortcutDescriptor? effectiveShortcut;
  final bool isCustomized;
  final bool isRecording;
  final VoidCallback onStartRecord;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final label = isRecording
        ? l10n.shortcutsRecordPrompt
        : (effectiveShortcut?.platformLabel ?? l10n.shortcutsNotBound);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    command.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12.5,
                      weight: FontWeight.w400,
                    ),
                  ),
                ),
                if (isCustomized) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: colors.bgAccentSubtle,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      l10n.shortcutsCustomizedBadge,
                      style: PolyglotTypography.monoBadge(
                        colors.accentPrimary,
                        size: 9,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          _ShortcutKeyPill(
            label: label,
            recording: isRecording,
            unbound: !isRecording && effectiveShortcut == null,
            tooltip: l10n.shortcutsClickToRecord,
            onTap: onStartRecord,
          ),
          if (isCustomized) ...[
            const SizedBox(width: 4),
            PolyglotIconButton(
              icon: Icons.restart_alt_rounded,
              tooltip: l10n.shortcutsResetOne,
              size: 14,
              padding: const EdgeInsets.all(4),
              onPressed: onReset,
            ),
          ],
        ],
      ),
    );
  }
}

final class _ShortcutKeyPill extends StatefulWidget {
  const _ShortcutKeyPill({
    required this.label,
    required this.recording,
    required this.unbound,
    required this.tooltip,
    required this.onTap,
  });

  final String label;
  final bool recording;
  final bool unbound;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_ShortcutKeyPill> createState() => _ShortcutKeyPillState();
}

final class _ShortcutKeyPillState extends State<_ShortcutKeyPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: PolyglotMotion.fast(context),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
            decoration: BoxDecoration(
              color: widget.recording
                  ? colors.bgAccentSubtle
                  : (_hovered ? colors.bgHover : colors.bgSubtle),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: widget.recording
                    ? colors.accentPrimary
                    : (_hovered ? colors.borderStrong : colors.borderSubtle),
              ),
            ),
            child: Text(
              widget.label,
              style: PolyglotTypography.monoBadge(
                widget.recording
                    ? colors.accentPrimary
                    : (widget.unbound
                          ? colors.textMuted
                          : colors.textSecondary),
                size: 11,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
