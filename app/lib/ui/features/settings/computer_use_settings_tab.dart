import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/computer_use_engine.dart';
import '../../../services/app_settings.dart';
import '../../../services/computer_use_service.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import 'settings_primitives.dart';

/// Settings tab & Guided OS Permission / Safety Controls for Cross-Platform
/// Computer Use (`M4-K`) on Windows and macOS.
final class ComputerUseSettingsTab extends StatefulWidget {
  const ComputerUseSettingsTab({
    super.key,
    required this.settingsService,
    required this.computerUseService,
  });

  final SettingsService settingsService;
  final ComputerUseService computerUseService;

  @override
  State<ComputerUseSettingsTab> createState() => _ComputerUseSettingsTabState();
}

final class _ComputerUseSettingsTabState extends State<ComputerUseSettingsTab> {
  final TextEditingController _blockedAppController = TextEditingController();
  bool _showWindowsScriptPreview = false;
  String? _notice;
  SettingsTone _noticeTone = SettingsTone.accent;

  @override
  void initState() {
    super.initState();
    if (widget.computerUseService.readiness == null &&
        !widget.computerUseService.isChecking) {
      unawaited(widget.computerUseService.refreshReadiness());
    }
  }

  @override
  void dispose() {
    _blockedAppController.dispose();
    super.dispose();
  }

  Future<void> _handleCheckAction(ComputerUseCheckItem item) async {
    if (item.id == 'win_uiaccess') {
      final scriptPath = await widget.computerUseService
          .generateWindowsElevatedSetupScript();
      final cmd =
          'powershell -NoProfile -ExecutionPolicy Bypass -File "$scriptPath"';
      await Clipboard.setData(ClipboardData(text: cmd));
      if (!mounted) return;
      setState(() {
        _showWindowsScriptPreview = true;
        _noticeTone = SettingsTone.success;
        _notice =
            'Saved script to $scriptPath and copied the elevated PowerShell command. Run it once in an Administrator terminal to install Tier-2 uiAccess support.';
      });
      return;
    }
    if (item.id == 'mac_signing') {
      const guide =
          '1. Open Keychain Access → Certificate Assistant → Create a Certificate (Code Signing, Self-Signed Root).\n'
          '2. Sign Polyglot.app: codesign --force --deep --sign "Polyglot Personal Dev" /Applications/Polyglot.app\n'
          '3. Re-grant Accessibility & Screen Recording once; grants now survive rebuilds.';
      await Clipboard.setData(const ClipboardData(text: guide));
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.accent;
        _notice = 'Copied macOS personal Keychain signing steps to clipboard.';
      });
      return;
    }
    await widget.computerUseService.openPermissionSettings(item.id);
  }

  Future<void> _addBlockedApp() async {
    final name = _blockedAppController.text.trim();
    if (name.isEmpty) return;
    final current = List<String>.of(
      widget.settingsService.settings.computerUseBlockedApps,
    );
    if (!current.any((a) => a.toLowerCase() == name.toLowerCase())) {
      current.add(name);
      await widget.settingsService.setComputerUseBlockedApps(current);
    }
    _blockedAppController.clear();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final cu = widget.computerUseService;

    return ListenableBuilder(
      listenable: Listenable.merge([widget.settingsService, cu]),
      builder: (context, _) {
        final settings = widget.settingsService.settings;
        final report = cu.readiness;
        final isWindowsPlatform =
            report?.platformLabel.toLowerCase().contains('windows') ??
            Platform.isWindows;
        final isElevatedSelected =
            settings.computerUseTier == ComputerUseTier.elevated;

        final safetyTone = cu.isEmergencyStopped
            ? SettingsTone.danger
            : cu.runState == ComputerUseRunState.pausedByUser
            ? SettingsTone.warning
            : SettingsTone.success;
        final safetyLabel = cu.isEmergencyStopped
            ? 'HALTED BY KILL-SWITCH'
            : switch (cu.runState) {
                ComputerUseRunState.idle => 'READY · STANDBY',
                ComputerUseRunState.active => 'ACTIVE RUN',
                ComputerUseRunState.pausedByUser => 'PAUSED BY USER',
                ComputerUseRunState.emergencyStopped => 'HALTED',
              };

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_notice != null) ...[
              SettingsNoticeBanner(
                message: _notice!,
                tone: _noticeTone,
                onDismiss: () => setState(() => _notice = null),
              ),
              const SizedBox(height: 14),
            ],

            // 1. Desktop Control & Privilege Tier
            SettingsSectionCard(
              eyebrow: 'DESKTOP AUTOMATION',
              title: 'Cross-Platform Computer Use',
              description:
                  'Inspect visible desktop windows and perform clicks, drags, or typing using native OS accessibility trees with screenshot fallback.',
              trailing: SettingsToggleSwitch(
                value: settings.computerUseEnabled,
                onChanged: (v) => unawaited(
                  widget.settingsService.setComputerUseEnabled(v),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Privilege Tier',
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 12.5,
                                weight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Choose whether automation runs only on regular windows or also Administrator windows.',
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
                      SettingsSegmentedControl<ComputerUseTier>(
                        value: settings.computerUseTier,
                        items: const [
                          (ComputerUseTier.standard, 'Standard'),
                          (ComputerUseTier.elevated, 'Elevated'),
                        ],
                        onChanged: (tier) => unawaited(
                          widget.settingsService.setComputerUseTier(tier),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 9),
                  SettingsNoticeBanner(
                    tone: isElevatedSelected
                        ? SettingsTone.warning
                        : SettingsTone.neutral,
                    icon: isElevatedSelected
                        ? Icons.admin_panel_settings_outlined
                        : Icons.verified_outlined,
                    message: isWindowsPlatform
                        ? (isElevatedSelected
                              ? 'Tier 2 (Elevated): Dispatches clicks, drags, and typing through a locally signed uiAccess helper in Program Files so Computer Use can also interact with Admin windows (Task Manager, Admin PowerShell).'
                              : 'Tier 1 (Standard): Works immediately on normal desktop windows with zero UAC prompts. Windows UIPI blocks input to Administrator windows.')
                        : (isElevatedSelected
                              ? 'Tier 2 (Elevated): Sign Polyglot.app with a personal Keychain certificate so macOS Accessibility & Screen Recording permissions persist across updates.'
                              : 'Tier 1 (Standard): Uses standard macOS Accessibility and Screen Recording permissions granted in System Settings.'),
                  ),
                  const SettingsCardDivider(),
                  SettingsToggleRow(
                    title: 'Expose Computer Use MCP tools to ACP agents',
                    subtitle:
                        'Attaches local cu_click, cu_drag, cu_type, cu_ui_tree, and cu_screenshot tools only while Computer Use is turned on.',
                    value: settings.computerUseMcpEnabled,
                    onChanged: (v) => unawaited(
                      widget.settingsService.setComputerUseMcpEnabled(v),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // 2. Active Safety Guardrails & Emergency Kill-Switch
            SettingsSectionCard(
              eyebrow: 'SAFETY GUARDRAILS',
              title: 'Instant Stop & User Override',
              description:
                  'Safety mechanisms stay at 0% idle overhead and automatically arm the moment an agent starts controlling your screen.',
              trailing: SettingsStatusBadge(
                label: safetyLabel,
                tone: safetyTone,
                showDot: true,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: colors.bgCanvas,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: colors.borderSubtle.withValues(alpha: 0.7),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.shield_outlined,
                          size: 15,
                          color: colors.accentPrimary,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'OS-global kill-switch & click-through border',
                                style: PolyglotTypography.uiLabel(
                                  colors.textPrimary,
                                  size: 12,
                                  weight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'A glowing non-blocking border frames your monitor while active. Press the hotkey from any app to abort immediately.',
                                style: PolyglotTypography.uiLabel(
                                  colors.textMuted,
                                  size: 11,
                                  weight: FontWeight.w400,
                                ).copyWith(height: 1.35),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        KbdBadge(
                          label: cu.killSwitchHotkeyLabel,
                          highlight: true,
                        ),
                      ],
                    ),
                  ),
                  const SettingsCardDivider(),
                  SettingsToggleRow(
                    title: 'Auto-pause when I move the mouse',
                    subtitle:
                        'Detects physical cursor movement during an active action and immediately yields control back to you.',
                    value: settings.computerUsePauseOnMouseMove,
                    onChanged: (v) => unawaited(
                      widget.settingsService.setComputerUsePauseOnMouseMove(v),
                    ),
                  ),
                  const SettingsCardDivider(),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          cu.isEmergencyStopped ||
                                  cu.runState ==
                                      ComputerUseRunState.pausedByUser
                              ? 'Computer Use is currently locked. Resume when you are ready to allow agent actions again.'
                              : 'Stop all active and queued Computer Use actions immediately.',
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11.5,
                            weight: FontWeight.w400,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      if (cu.isEmergencyStopped ||
                          cu.runState == ComputerUseRunState.pausedByUser)
                        SettingsButton(
                          label: 'Clear Lock & Resume',
                          icon: Icons.play_arrow_rounded,
                          variant: SettingsButtonVariant.primary,
                          onTap: cu.clearStopAndResume,
                        )
                      else
                        SettingsButton(
                          label: 'Emergency Stop',
                          icon: Icons.stop_circle_outlined,
                          variant: SettingsButtonVariant.danger,
                          onTap: () => cu.emergencyStop(),
                        ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // 3. OS Permission Readiness & Live Self-Test
            SettingsSectionCard(
              eyebrow:
                  'OS READINESS · ${(report?.platformLabel ?? (isWindowsPlatform ? 'Windows' : 'macOS')).toUpperCase()}',
              title: 'Permissions & Live Self-Test',
              description:
                  report?.summary ??
                  'Check OS accessibility permissions below, then run Self-Test to confirm Polyglot can enumerate non-sensitive desktop windows.',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SettingsButton(
                    label: cu.isChecking ? 'Checking…' : 'Re-check',
                    icon: Icons.refresh_rounded,
                    variant: SettingsButtonVariant.secondary,
                    compact: true,
                    loading: cu.isChecking,
                    onTap: cu.isChecking
                        ? null
                        : () => unawaited(cu.refreshReadiness()),
                  ),
                  const SizedBox(width: 6),
                  SettingsButton(
                    label: cu.isRunningSelfTest ? 'Testing…' : 'Self-Test',
                    icon: Icons.fact_check_outlined,
                    variant: SettingsButtonVariant.primary,
                    compact: true,
                    loading: cu.isRunningSelfTest,
                    onTap: cu.isRunningSelfTest
                        ? null
                        : () => unawaited(cu.runSelfTestListWindows()),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (report != null)
                    for (var i = 0; i < report.checks.length; i++)
                      _buildCheckItem(
                        context,
                        colors,
                        report.checks[i],
                        isLast: i == report.checks.length - 1,
                      ),
                  if (isWindowsPlatform) ...[
                    const SettingsCardDivider(),
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Windows Tier-2 uiAccess helper script',
                                style: PolyglotTypography.uiLabel(
                                  colors.textPrimary,
                                  size: 12,
                                  weight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Auditable PowerShell script that compiles and locally signs polyglot-cu-helper.exe under Program Files.',
                                style: PolyglotTypography.uiLabel(
                                  colors.textMuted,
                                  size: 11,
                                  weight: FontWeight.w400,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        SettingsButton(
                          label: _showWindowsScriptPreview
                              ? 'Hide Script'
                              : 'Preview Script',
                          icon: Icons.code_rounded,
                          variant: SettingsButtonVariant.secondary,
                          compact: true,
                          onTap: () => setState(
                            () => _showWindowsScriptPreview =
                                !_showWindowsScriptPreview,
                          ),
                        ),
                        SettingsButton(
                          label: 'Generate & Copy Admin Command',
                          icon: PolyglotIcons.copy,
                          variant: SettingsButtonVariant.secondary,
                          compact: true,
                          onTap: () => unawaited(
                            _handleCheckAction(
                              const ComputerUseCheckItem(
                                id: 'win_uiaccess',
                                title: '',
                                detail: '',
                                status: ComputerUseCheckStatus.optionalUpgrade,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_showWindowsScriptPreview) ...[
                      const SizedBox(height: 10),
                      Container(
                        constraints: const BoxConstraints(maxHeight: 150),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: colors.bgCanvas,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: colors.borderSubtle.withValues(alpha: 0.75),
                          ),
                        ),
                        child: SingleChildScrollView(
                          child: SelectableText(
                            ComputerUseEngine.windowsElevatedSetupScriptSource,
                            style: PolyglotTypography.mono(
                              colors.textSecondary,
                              size: 10,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                  if (cu.lastDiscoveredWindows.isNotEmpty) ...[
                    const SettingsCardDivider(),
                    Row(
                      children: [
                        Text(
                          'SELF-TEST RESULT',
                          style: PolyglotTypography.monoBadge(
                            colors.textMuted,
                            size: 10,
                          ),
                        ),
                        const SizedBox(width: 8),
                        SettingsStatusBadge(
                          label:
                              '${cu.lastDiscoveredWindows.length} VISIBLE WINDOWS',
                          tone: SettingsTone.success,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final w in cu.lastDiscoveredWindows.take(8))
                          SettingsFilterChip(
                            label:
                                '${w.processName}${w.isElevated ? ' [Admin]' : ''}: ${w.title}',
                            mono: true,
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),

            const SizedBox(height: 16),

            // 4. Sensitive Application Denylist
            SettingsSectionCard(
              eyebrow: 'PRIVACY BOUNDARY',
              title: 'Sensitive Application Denylist',
              description:
                  'Polyglot automatically hides and blocks all Computer Use input targeting password managers, banking apps, or any process name below.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (settings.computerUseBlockedApps.isEmpty)
                    Text(
                      'No blocked applications configured.',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    )
                  else
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final app in settings.computerUseBlockedApps)
                          SettingsFilterChip(
                            label: app,
                            mono: true,
                            onRemove: () {
                              final next = settings.computerUseBlockedApps
                                  .where((a) => a != app)
                                  .toList(growable: false);
                              unawaited(
                                widget.settingsService
                                    .setComputerUseBlockedApps(next),
                              );
                            },
                          ),
                      ],
                    ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: SettingsTextField(
                          controller: _blockedAppController,
                          hintText:
                              'Add app or process name (e.g. 1Password, Banking)',
                          leadingIcon: Icons.block_rounded,
                          onSubmitted: (_) => unawaited(_addBlockedApp()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SettingsButton(
                        label: 'Block App',
                        icon: Icons.add_rounded,
                        variant: SettingsButtonVariant.secondary,
                        onTap: () => unawaited(_addBlockedApp()),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildCheckItem(
    BuildContext context,
    PolyglotColors colors,
    ComputerUseCheckItem item, {
    required bool isLast,
  }) {
    final isDark = context.isDark;
    final warnColor = isDark
        ? const Color(0xFFF59E0B)
        : const Color(0xFFD97706);

    final (IconData icon, Color color) = switch (item.status) {
      ComputerUseCheckStatus.granted => (
        Icons.check_circle_rounded,
        colors.statusOk,
      ),
      ComputerUseCheckStatus.needsAction => (
        Icons.warning_amber_rounded,
        colors.statusDanger,
      ),
      ComputerUseCheckStatus.optionalUpgrade => (
        Icons.shield_outlined,
        warnColor,
      ),
      ComputerUseCheckStatus.unavailable => (
        Icons.block_rounded,
        colors.textMuted,
      ),
    };

    return Container(
      margin: EdgeInsets.only(bottom: isLast ? 0 : 7),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.7)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  item.detail,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11,
                    weight: FontWeight.w400,
                  ).copyWith(height: 1.35),
                ),
              ],
            ),
          ),
          if (item.actionLabel != null) ...[
            const SizedBox(width: 10),
            SettingsButton(
              label: item.actionLabel!,
              icon: Icons.arrow_forward_rounded,
              variant: item.status == ComputerUseCheckStatus.needsAction
                  ? SettingsButtonVariant.primary
                  : SettingsButtonVariant.secondary,
              compact: true,
              onTap: () => unawaited(_handleCheckAction(item)),
            ),
          ],
        ],
      ),
    );
  }
}
