import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/computer_use_engine.dart';
import '../../../infra/cu_backend_presets.dart';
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
  late final TextEditingController _customCmdController;
  late final TextEditingController _customArgsController;
  late final TextEditingController _cuaSandboxController;
  late final TextEditingController _cuaDirectTargetController;
  late final TextEditingController _cuaDirectUrlController;
  late final TextEditingController _cuaDirectTokenController;
  bool _showWindowsScriptPreview = false;
  String? _notice;
  SettingsTone _noticeTone = SettingsTone.accent;

  @override
  void initState() {
    super.initState();
    final s = widget.settingsService.settings;
    _customCmdController = TextEditingController(
      text: s.computerUseCustomCommand,
    );
    _customArgsController = TextEditingController(
      text: s.computerUseCustomArgs,
    );
    _cuaSandboxController = TextEditingController(
      text: s.computerUseCuaSandboxName,
    );
    _cuaDirectTargetController = TextEditingController(
      text: s.computerUseCuaDirectTarget,
    );
    _cuaDirectUrlController = TextEditingController(
      text: s.computerUseCuaDirectUrl,
    );
    _cuaDirectTokenController = TextEditingController(
      text: s.computerUseCuaDirectToken,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.computerUseService.readiness == null &&
          !widget.computerUseService.isChecking) {
        unawaited(widget.computerUseService.refreshReadiness());
      } else if (widget.computerUseService.detectedBackends.isEmpty &&
          !widget.computerUseService.isDetectingBackends) {
        unawaited(widget.computerUseService.refreshBackends());
      }
    });
  }

  @override
  void dispose() {
    _blockedAppController.dispose();
    _customCmdController.dispose();
    _customArgsController.dispose();
    _cuaSandboxController.dispose();
    _cuaDirectTargetController.dispose();
    _cuaDirectUrlController.dispose();
    _cuaDirectTokenController.dispose();
    super.dispose();
  }

  Future<void> _saveCuaConfig() async {
    await widget.settingsService.setComputerUseCuaSandboxName(
      _cuaSandboxController.text,
    );
    await widget.settingsService.setComputerUseCuaDirectTarget(
      _cuaDirectTargetController.text,
    );
    await widget.settingsService.setComputerUseCuaDirectUrl(
      _cuaDirectUrlController.text,
    );
    await widget.settingsService.setComputerUseCuaDirectToken(
      _cuaDirectTokenController.text,
    );
    if (!mounted) return;
    final mode = widget.settingsService.settings.computerUseCuaMode;
    setState(() {
      _noticeTone = SettingsTone.success;
      _notice = mode == CuaConnectionMode.direct
          ? 'Saved CUA Direct connection settings (token passed via env only).'
          : 'Saved CUA Sandbox target settings.';
    });
  }

  Future<void> _copyCuaCommand(String cmd, String label) async {
    await Clipboard.setData(ClipboardData(text: cmd));
    if (!mounted) return;
    setState(() {
      _noticeTone = SettingsTone.accent;
      _notice = 'Copied $label command: $cmd';
    });
  }

  Future<void> _copyBackendInstall(ComputerUseBackendPreset preset) async {
    final isMac =
        widget.computerUseService.readiness?.platformLabel
            .toLowerCase()
            .contains('mac') ??
        Platform.isMacOS;
    final cmd = preset.installCommandFor(isMac ? 'macos' : 'windows');
    await Clipboard.setData(ClipboardData(text: cmd));
    if (!mounted) return;
    setState(() {
      _noticeTone = SettingsTone.accent;
      _notice = 'Copied ${preset.name} install command: $cmd';
    });
  }

  Future<void> _saveCustomBackend() async {
    await widget.settingsService.setComputerUseCustomCommand(
      _customCmdController.text,
    );
    await widget.settingsService.setComputerUseCustomArgs(
      _customArgsController.text,
    );
    if (!mounted) return;
    setState(() {
      _noticeTone = SettingsTone.success;
      _notice = 'Saved custom Computer Use stdio MCP command.';
    });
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
                        'Attaches local cu_click, cu_drag, cu_type, cu_hotkey, cu_scroll, cu_focus_window, cu_ui_tree, cu_screenshot, and cu_backend_call tools to new or reconnected Antigravity, Codex, Grok, and HTTP-MCP sessions while Computer Use is turned on.',
                    value: settings.computerUseMcpEnabled,
                    onChanged: (v) => unawaited(
                      widget.settingsService.setComputerUseMcpEnabled(v),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // 2. Pluggable Automation Backend (Terminator / Peekaboo / CUA)
            SettingsSectionCard(
              eyebrow: 'AUTOMATION BACKENDS · LAZY STDIO MCP PROXY',
              title: 'Execution Engine & Presets',
              description:
                  'Proxy Terminator (Windows UIA), Peekaboo (macOS AX + ScreenCaptureKit), or CUA (Background & Sandboxes) through Polyglot\'s safety gateway with 0% idle overhead.',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SettingsStatusBadge(
                    label: cu.isExternalBackendConnected
                        ? '${cu.effectiveBackendLabel.toUpperCase()} · LIVE'
                        : cu.effectiveBackendLabel.toUpperCase(),
                    tone: cu.isExternalBackendConnected
                        ? SettingsTone.success
                        : SettingsTone.accent,
                    showDot: true,
                  ),
                  const SizedBox(width: 6),
                  if (cu.isExternalBackendConnected) ...[
                    SettingsButton(
                      label: 'Disconnect',
                      icon: Icons.link_off_rounded,
                      variant: SettingsButtonVariant.secondary,
                      compact: true,
                      onTap: () => unawaited(cu.disconnectExternalBackend()),
                    ),
                    const SizedBox(width: 6),
                  ],
                  SettingsButton(
                    label: cu.isDetectingBackends ? 'Scanning…' : 'Detect',
                    icon: Icons.refresh_rounded,
                    variant: SettingsButtonVariant.secondary,
                    compact: true,
                    loading: cu.isDetectingBackends,
                    onTap: cu.isDetectingBackends
                        ? null
                        : () => unawaited(cu.refreshBackends()),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final id in ComputerUseBackendId.values)
                        SettingsFilterChip(
                          label: id.label,
                          selected: settings.computerUseBackend == id,
                          onTap: () => unawaited(
                            widget.settingsService.setComputerUseBackend(id),
                          ),
                        ),
                    ],
                  ),
                  const SettingsCardDivider(),
                  for (var i = 0; i < ComputerUseBackendRegistry.presets.length; i++)
                    _buildBackendPresetRow(
                      context,
                      colors,
                      ComputerUseBackendRegistry.presets[i],
                      cu.detectedBackends
                          .where(
                            (d) =>
                                d.preset.id ==
                                ComputerUseBackendRegistry.presets[i].id,
                          )
                          .firstOrNull,
                      isWindowsPlatform: isWindowsPlatform,
                      isLast: i == ComputerUseBackendRegistry.presets.length - 1,
                    ),
                  if (settings.computerUseBackend ==
                      ComputerUseBackendId.cua) ...[
                    const SettingsCardDivider(),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'CUA Connection Mode',
                                style: PolyglotTypography.uiLabel(
                                  colors.textPrimary,
                                  size: 12,
                                  weight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Switch cleanly between isolated CUA Sandboxes (containers / VMs) and Direct host/remote cua-spacesd or daemon connections.',
                                style: PolyglotTypography.uiLabel(
                                  colors.textMuted,
                                  size: 11,
                                  weight: FontWeight.w400,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        SettingsSegmentedControl<CuaConnectionMode>(
                          value: settings.computerUseCuaMode,
                          items: const [
                            (CuaConnectionMode.sandbox, 'Sandbox'),
                            (CuaConnectionMode.direct, 'Direct'),
                          ],
                          onChanged: (mode) => unawaited(
                            widget.settingsService.setComputerUseCuaMode(mode),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (settings.computerUseCuaMode ==
                        CuaConnectionMode.sandbox) ...[
                      Row(
                        children: [
                          Expanded(
                            child: SettingsTextField(
                              controller: _cuaSandboxController,
                              hintText: 'Sandbox name (e.g. dev)',
                              leadingIcon: Icons.inventory_2_outlined,
                              mono: true,
                              onSubmitted: (_) => unawaited(_saveCuaConfig()),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SettingsButton(
                            label: cu.isDiscoveringCuaTargets
                                ? 'Listing…'
                                : 'List Sandboxes',
                            icon: Icons.search_rounded,
                            variant: SettingsButtonVariant.secondary,
                            loading: cu.isDiscoveringCuaTargets,
                            onTap: cu.isDiscoveringCuaTargets
                                ? null
                                : () => unawaited(cu.discoverCuaTargets()),
                          ),
                          const SizedBox(width: 8),
                          SettingsButton(
                            label: 'Save',
                            icon: Icons.check_rounded,
                            variant: SettingsButtonVariant.primary,
                            onTap: () => unawaited(_saveCuaConfig()),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SettingsButton(
                            label: 'Copy Create Sandbox Cmd',
                            icon: PolyglotIcons.copy,
                            variant: SettingsButtonVariant.secondary,
                            compact: true,
                            onTap: () => unawaited(
                              _copyCuaCommand(
                                'cua sb create linux --name dev',
                                'CUA create sandbox',
                              ),
                            ),
                          ),
                          for (final target in cu.discoveredCuaTargets)
                            SettingsFilterChip(
                              label: target,
                              mono: true,
                              selected:
                                  settings.computerUseCuaSandboxName == target,
                              onTap: () {
                                _cuaSandboxController.text = target;
                                unawaited(
                                  widget.settingsService
                                      .setComputerUseCuaSandboxName(target),
                                );
                              },
                            ),
                        ],
                      ),
                    ] else ...[
                      Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: SettingsTextField(
                              controller: _cuaDirectTargetController,
                              hintText: 'Direct target alias (e.g. local-host)',
                              leadingIcon: Icons.computer_rounded,
                              mono: true,
                              onSubmitted: (_) => unawaited(_saveCuaConfig()),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 3,
                            child: SettingsTextField(
                              controller: _cuaDirectUrlController,
                              hintText:
                                  'CUA Daemon URL (optional, e.g. http://127.0.0.1:8000)',
                              leadingIcon: Icons.link_rounded,
                              mono: true,
                              onSubmitted: (_) => unawaited(_saveCuaConfig()),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: SettingsTextField(
                              controller: _cuaDirectTokenController,
                              hintText:
                                  'Direct daemon/spacesd token (optional · passed via env only)',
                              leadingIcon: Icons.key_rounded,
                              mono: true,
                              obscureText: true,
                              onSubmitted: (_) => unawaited(_saveCuaConfig()),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SettingsButton(
                            label: cu.isDiscoveringCuaTargets
                                ? 'Listing…'
                                : 'List Targets',
                            icon: Icons.search_rounded,
                            variant: SettingsButtonVariant.secondary,
                            loading: cu.isDiscoveringCuaTargets,
                            onTap: cu.isDiscoveringCuaTargets
                                ? null
                                : () => unawaited(cu.discoverCuaTargets()),
                          ),
                          const SizedBox(width: 8),
                          SettingsButton(
                            label: 'Save',
                            icon: Icons.check_rounded,
                            variant: SettingsButtonVariant.primary,
                            onTap: () => unawaited(_saveCuaConfig()),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SettingsButton(
                            label: 'Copy Direct Host Setup',
                            icon: PolyglotIcons.copy,
                            variant: SettingsButtonVariant.secondary,
                            compact: true,
                            onTap: () => unawaited(
                              _copyCuaCommand(
                                'cua host setup --direct 127.0.0.1:3211 --share desktop',
                                'CUA direct host setup',
                              ),
                            ),
                          ),
                          SettingsButton(
                            label: 'Copy Register Target Cmd',
                            icon: PolyglotIcons.copy,
                            variant: SettingsButtonVariant.secondary,
                            compact: true,
                            onTap: () => unawaited(
                              _copyCuaCommand(
                                'cua sb create --on direct:127.0.0.1:3211 --name local-host',
                                'CUA direct target registration',
                              ),
                            ),
                          ),
                          SettingsButton(
                            label: 'Copy Host Consent Cmd',
                            icon: PolyglotIcons.copy,
                            variant: SettingsButtonVariant.secondary,
                            compact: true,
                            onTap: () => unawaited(
                              _copyCuaCommand(
                                'cua do-host-consent; cua do switch host',
                                'CUA host consent',
                              ),
                            ),
                          ),
                          for (final target in cu.discoveredCuaTargets)
                            SettingsFilterChip(
                              label: target,
                              mono: true,
                              selected:
                                  settings.computerUseCuaDirectTarget == target,
                              onTap: () {
                                _cuaDirectTargetController.text = target;
                                unawaited(
                                  widget.settingsService
                                      .setComputerUseCuaDirectTarget(target),
                                );
                              },
                            ),
                        ],
                      ),
                    ],
                  ],
                  if (settings.computerUseBackend ==
                      ComputerUseBackendId.custom) ...[
                    const SettingsCardDivider(),
                    Text(
                      'Custom stdio MCP Server',
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: SettingsTextField(
                            controller: _customCmdController,
                            hintText: 'Executable (e.g. npx, uvx, WindowsMCP.NET.exe)',
                            leadingIcon: Icons.terminal_rounded,
                            onSubmitted: (_) => unawaited(_saveCustomBackend()),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 3,
                          child: SettingsTextField(
                            controller: _customArgsController,
                            hintText: 'Arguments (e.g. -y windows-mcp)',
                            onSubmitted: (_) => unawaited(_saveCustomBackend()),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SettingsButton(
                          label: 'Save',
                          icon: Icons.check_rounded,
                          variant: SettingsButtonVariant.primary,
                          onTap: () => unawaited(_saveCustomBackend()),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),

            const SizedBox(height: 16),

            // 3. Active Safety Guardrails & Emergency Kill-Switch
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
                    title: 'Require approval for desktop input actions',
                    subtitle:
                        'Enforces explicit confirmation for clicks, drags, typing, hotkeys, scrolling, and native backend tool calls.',
                    value: settings.computerUseRequireApproval,
                    onChanged: (v) => unawaited(
                      widget.settingsService.setComputerUseRequireApproval(v),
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
                      else ...[
                        if (cu.runState == ComputerUseRunState.active) ...[
                          SettingsButton(
                            label: 'Release Control',
                            icon: Icons.check_circle_outline_rounded,
                            variant: SettingsButtonVariant.secondary,
                            onTap: () => unawaited(cu.releaseActiveControl()),
                          ),
                          const SizedBox(width: 8),
                        ],
                        SettingsButton(
                          label: 'Emergency Stop',
                          icon: Icons.stop_circle_outlined,
                          variant: SettingsButtonVariant.danger,
                          onTap: () => cu.emergencyStop(),
                        ),
                      ],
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

  Widget _buildBackendPresetRow(
    BuildContext context,
    PolyglotColors colors,
    ComputerUseBackendPreset preset,
    ComputerUseBackendDetection? detection, {
    required bool isWindowsPlatform,
    required bool isLast,
  }) {
    final status = detection?.status;
    final (String badgeLabel, SettingsTone badgeTone) = switch (status) {
      ComputerUseBackendStatus.installed => ('INSTALLED', SettingsTone.success),
      ComputerUseBackendStatus.runnableViaNpx => (
        'NPX READY',
        SettingsTone.accent,
      ),
      ComputerUseBackendStatus.unsupportedPlatform => (
        'OTHER OS',
        SettingsTone.neutral,
      ),
      ComputerUseBackendStatus.notInstalled || null => (
        'NOT INSTALLED',
        SettingsTone.warning,
      ),
    };
    final platformKey = isWindowsPlatform ? 'windows' : 'macos';
    final supportedHere = preset.supportsPlatform(platformKey);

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
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      preset.name,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12,
                        weight: FontWeight.w600,
                      ),
                    ),
                    SettingsStatusBadge(
                      label: preset.roleLabel.toUpperCase(),
                      tone: SettingsTone.neutral,
                    ),
                    SettingsStatusBadge(
                      label: badgeLabel,
                      tone: badgeTone,
                      showDot: status == ComputerUseBackendStatus.installed,
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  detection?.detail ?? preset.tagline,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11,
                    weight: FontWeight.w400,
                  ).copyWith(height: 1.35),
                ),
              ],
            ),
          ),
          if (supportedHere) ...[
            const SizedBox(width: 10),
            SettingsButton(
              label: 'Copy Install',
              icon: PolyglotIcons.copy,
              variant: SettingsButtonVariant.secondary,
              compact: true,
              onTap: () => unawaited(_copyBackendInstall(preset)),
            ),
          ],
        ],
      ),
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
