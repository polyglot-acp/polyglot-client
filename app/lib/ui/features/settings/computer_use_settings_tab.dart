import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/computer_use_engine.dart';
import '../../../services/app_settings.dart';
import '../../../services/computer_use_service.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';

/// Settings tab & Guided OS Permission / Elevated-Access Wizard for
/// Cross-Platform Computer Use (`M4-K`) on Windows and macOS.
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
        _notice =
            'Generated auditable script at $scriptPath and copied elevated PowerShell command to clipboard.';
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
        _notice = 'Copied macOS personal Keychain signing guide to clipboard.';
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
    final isDark = context.isDark;
    final warnColor = isDark
        ? const Color(0xFFF59E0B)
        : const Color(0xFFD97706);

    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.settingsService,
        widget.computerUseService,
      ]),
      builder: (context, _) {
        final settings = widget.settingsService.settings;
        final cu = widget.computerUseService;
        final report = cu.readiness;
        final isWindowsPlatform =
            report?.platformLabel.toLowerCase().contains('windows') ??
            Platform.isWindows;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // 1. Master Controls, Tier Selector & Safety Kill-Switch
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colors.bgElevated,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.desktop_windows_rounded,
                        size: 17,
                        color: colors.accentPrimary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Cross-Platform Computer Use',
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 13.5,
                                weight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              'Hybrid UI Automation / macOS AX accessibility tree + screenshot fallback with strict safety gates',
                              style: PolyglotTypography.uiLabel(
                                colors.textMuted,
                                size: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: settings.computerUseEnabled,
                        onChanged: widget.settingsService.setComputerUseEnabled,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // Privilege Tier selector
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'OS Privilege Tier',
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 12.5,
                                weight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              isWindowsPlatform
                                  ? 'Standard works instantly with zero UAC; Elevated adds signed uiAccess for Admin windows'
                                  : 'Standard requires Accessibility + Screen Recording; Elevated adds persistent signing',
                              style: PolyglotTypography.uiLabel(
                                colors.textMuted,
                                size: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: colors.bgCanvas,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: colors.borderSubtle),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final tier in ComputerUseTier.values)
                              GestureDetector(
                                onTap: () => widget.settingsService
                                    .setComputerUseTier(tier),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: settings.computerUseTier == tier
                                        ? colors.bgSubtle
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    tier == ComputerUseTier.standard
                                        ? 'Standard'
                                        : 'Elevated',
                                    style: PolyglotTypography.uiLabel(
                                      settings.computerUseTier == tier
                                          ? colors.textPrimary
                                          : colors.textMuted,
                                      size: 11,
                                      weight: settings.computerUseTier == tier
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _SwitchRow(
                    title: 'Expose Computer Use MCP to ACP agents',
                    subtitle:
                        'Attaches loopback polyglot_computer_use tools only while Computer Use is enabled',
                    value: settings.computerUseMcpEnabled,
                    onChanged: widget.settingsService.setComputerUseMcpEnabled,
                  ),
                  const SizedBox(height: 6),
                  _SwitchRow(
                    title: 'Auto-pause on physical user mouse takeover',
                    subtitle:
                        'Pauses control on physical mouse movement; global kill-switch (${cu.killSwitchHotkeyLabel}) & click-through border auto-arm during runs',
                    value: settings.computerUsePauseOnMouseMove,
                    onChanged:
                        widget.settingsService.setComputerUsePauseOnMouseMove,
                  ),
                  const SizedBox(height: 10),
                  // Safety kill-switch bar
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: (cu.isEmergencyStopped
                                  ? colors.statusDanger
                                  : colors.statusOk)
                              .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          cu.isEmergencyStopped
                              ? 'HALTED BY KILL-SWITCH'
                              : 'SAFETY STATE: ${cu.runState.name.toUpperCase()}',
                          style: PolyglotTypography.monoBadge(
                            cu.isEmergencyStopped
                                ? colors.statusDanger
                                : colors.statusOk,
                            size: 9.5,
                          ),
                        ),
                      ),
                      const Spacer(),
                      if (cu.isEmergencyStopped ||
                          cu.runState == ComputerUseRunState.pausedByUser)
                        _SmallBtn(
                          label: 'Clear Safety Lock',
                          icon: Icons.play_arrow_rounded,
                          primary: true,
                          onTap: cu.clearStopAndResume,
                        )
                      else
                        _SmallBtn(
                          label: 'Emergency Kill-Switch',
                          icon: Icons.stop_circle_outlined,
                          danger: true,
                          onTap: () => cu.emergencyStop(),
                        ),
                    ],
                  ),
                ],
              ),
            ),

            if (_notice != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: colors.bgAccentSubtle.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _notice!,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 11.5,
                  ),
                ),
              ),
            ],

            const SizedBox(height: 14),

            // 2. Guided OS Permission & Elevated-Access Wizard
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colors.bgElevated,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'GUIDED OS PERMISSION WIZARD · ${(report?.platformLabel ?? (isWindowsPlatform ? 'Windows' : 'macOS')).toUpperCase()}',
                          style: PolyglotTypography.monoBadge(
                            colors.textMuted,
                            size: 10,
                          ),
                        ),
                      ),
                      _SmallBtn(
                        label: cu.isChecking ? 'Checking…' : 'Re-check',
                        icon: Icons.refresh_rounded,
                        onTap: cu.isChecking ? null : cu.refreshReadiness,
                      ),
                      const SizedBox(width: 6),
                      _SmallBtn(
                        label: cu.isRunningSelfTest
                            ? 'Testing…'
                            : 'Self-Test Windows',
                        icon: Icons.fact_check_outlined,
                        primary: true,
                        onTap: cu.isRunningSelfTest
                            ? null
                            : cu.runSelfTestListWindows,
                      ),
                    ],
                  ),
                  if (report != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      report.summary,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 12,
                      ),
                    ),
                    const SizedBox(height: 10),
                    for (final item in report.checks)
                      Container(
                        margin: const EdgeInsets.only(bottom: 7),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: colors.bgCanvas,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: colors.borderSubtle),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 1.5),
                              child: Icon(
                                switch (item.status) {
                                  ComputerUseCheckStatus.granted =>
                                    Icons.check_circle_rounded,
                                  ComputerUseCheckStatus.needsAction =>
                                    Icons.warning_amber_rounded,
                                  ComputerUseCheckStatus.optionalUpgrade =>
                                    Icons.shield_outlined,
                                  ComputerUseCheckStatus.unavailable =>
                                    Icons.block_rounded,
                                },
                                size: 15,
                                color: switch (item.status) {
                                  ComputerUseCheckStatus.granted =>
                                    colors.statusOk,
                                  ComputerUseCheckStatus.needsAction =>
                                    colors.statusDanger,
                                  ComputerUseCheckStatus.optionalUpgrade =>
                                    warnColor,
                                  ComputerUseCheckStatus.unavailable =>
                                    colors.textMuted,
                                },
                              ),
                            ),
                            const SizedBox(width: 9),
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
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (item.actionLabel != null) ...[
                              const SizedBox(width: 8),
                              _SmallBtn(
                                label: item.actionLabel!,
                                icon: Icons.arrow_forward_rounded,
                                onTap: () => _handleCheckAction(item),
                              ),
                            ],
                          ],
                        ),
                      ),
                  ],

                  if (isWindowsPlatform) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        _SmallBtn(
                          label: _showWindowsScriptPreview
                              ? 'Hide Windows uiAccess Script'
                              : 'Preview Windows uiAccess Script',
                          icon: Icons.code_rounded,
                          onTap: () => setState(
                            () => _showWindowsScriptPreview =
                                !_showWindowsScriptPreview,
                          ),
                        ),
                        const SizedBox(width: 8),
                        _SmallBtn(
                          label: 'Generate & Copy Command',
                          icon: PolyglotIcons.copy,
                          onTap: () => _handleCheckAction(
                            const ComputerUseCheckItem(
                              id: 'win_uiaccess',
                              title: '',
                              detail: '',
                              status: ComputerUseCheckStatus.optionalUpgrade,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_showWindowsScriptPreview) ...[
                      const SizedBox(height: 8),
                      Container(
                        constraints: const BoxConstraints(maxHeight: 150),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: colors.bgCanvas,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: colors.borderSubtle),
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
                    const SizedBox(height: 10),
                    Text(
                      'LIVE SELF-TEST · ${cu.lastDiscoveredWindows.length} NON-SENSITIVE WINDOWS VISIBLE',
                      style: PolyglotTypography.monoBadge(
                        colors.statusOk,
                        size: 9.5,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 5,
                      children: [
                        for (final w in cu.lastDiscoveredWindows.take(8))
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: colors.bgCanvas,
                              borderRadius: BorderRadius.circular(5),
                              border: Border.all(color: colors.borderSubtle),
                            ),
                            child: Text(
                              '${w.processName}${w.isElevated ? ' [Admin]' : ''}: ${w.title}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.mono(
                                colors.textSecondary,
                                size: 10,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),

            const SizedBox(height: 14),

            // 3. Sensitive App Denylist
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colors.bgElevated,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'SENSITIVE APPLICATION DENYLIST',
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 10,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Computer Use automatically filters and refuses input targeting these apps.',
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 11.5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final app in settings.computerUseBlockedApps)
                        Container(
                          padding: const EdgeInsets.fromLTRB(8, 3, 4, 3),
                          decoration: BoxDecoration(
                            color: colors.bgCanvas,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: colors.borderSubtle),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                app,
                                style: PolyglotTypography.mono(
                                  colors.textPrimary,
                                  size: 10.5,
                                ),
                              ),
                              const SizedBox(width: 4),
                              InkWell(
                                onTap: () {
                                  final next = settings.computerUseBlockedApps
                                      .where((a) => a != app)
                                      .toList();
                                  unawaited(
                                    widget.settingsService
                                        .setComputerUseBlockedApps(next),
                                  );
                                },
                                child: Icon(
                                  PolyglotIcons.close,
                                  size: 12,
                                  color: colors.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 9),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _blockedAppController,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 11.5,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            hintText: 'Add app name to block (e.g. Banking)',
                            filled: true,
                            fillColor: colors.bgCanvas,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(7),
                              borderSide: BorderSide(color: colors.borderSubtle),
                            ),
                          ),
                          onSubmitted: (_) => _addBlockedApp(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _SmallBtn(
                        label: 'Block App',
                        icon: Icons.add_rounded,
                        onTap: _addBlockedApp,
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
}

final class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                  weight: FontWeight.w500,
                ),
              ),
              Text(
                subtitle,
                style: PolyglotTypography.uiLabel(colors.textMuted, size: 11),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Switch(value: value, onChanged: onChanged),
      ],
    );
  }
}

final class _SmallBtn extends StatelessWidget {
  const _SmallBtn({
    required this.label,
    required this.icon,
    this.onTap,
    this.primary = false,
    this.danger = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final bool primary;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bg = danger
        ? colors.statusDanger.withValues(alpha: 0.14)
        : (primary ? colors.accentPrimary : colors.bgCanvas);
    final fg = danger
        ? colors.statusDanger
        : (primary ? Colors.white : colors.textPrimary);
    return Opacity(
      opacity: onTap != null ? 1.0 : 0.45,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(7),
            border: (primary || danger)
                ? null
                : Border.all(color: colors.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: fg),
              const SizedBox(width: 5),
              Text(
                label,
                style: PolyglotTypography.uiLabel(
                  fg,
                  size: 11,
                  weight: (primary || danger)
                      ? FontWeight.w600
                      : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
