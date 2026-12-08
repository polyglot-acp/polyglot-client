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

/// Result-oriented Settings tab for Desktop Computer Use (`M4-K`).
///
/// Organizes controls around clear user outcomes — what switching something on
/// or off actually does — while keeping advanced setup steps tucked away until
/// the user selects that mode.
final class ComputerUseSettingsTab extends StatefulWidget {
  const ComputerUseSettingsTab({
    super.key,
    required this.settingsService,
    required this.computerUseService,
    this.onDraftAgentPrompt,
  });

  final SettingsService settingsService;
  final ComputerUseService computerUseService;

  /// Optional callback that closes Settings and prefills the active chat
  /// composer textarea so the user can press Enter to have their agent install
  /// or configure missing Computer Use toolchains.
  final ValueChanged<String>? onDraftAgentPrompt;

  /// Builds a ready-to-send prompt asking the active agent to install and
  /// verify a missing Computer Use backend preset on [platform] (`windows` or
  /// `macos`).
  static String buildBackendSetupPrompt(
    ComputerUseBackendPreset preset, {
    required String platform,
  }) {
    final isMac = platform == 'macos';
    final osName = isMac ? 'macOS' : 'Windows';
    final cmd = preset.installCommandFor(isMac ? 'macos' : 'windows');
    return 'Please install and verify the ${preset.name} Computer Use toolchain on this $osName machine so Polyglot can use it.\n'
        'Recommended install command:\n$cmd\n'
        'After installing, verify the CLI is available on PATH (and check any prerequisites if needed), then let me know when I can click Refresh in Polyglot Settings → Computer Use.';
  }

  /// Builds a ready-to-send prompt asking the active agent to run a local
  /// Computer Use setup command (e.g. CUA sandbox/direct setup or Windows
  /// uiAccess helper setup).
  static String buildCommandSetupPrompt({
    required String taskTitle,
    required String command,
    String? extraNotes,
  }) {
    final notes = (extraNotes != null && extraNotes.trim().isNotEmpty)
        ? '\nNotes: ${extraNotes.trim()}'
        : '';
    return 'Please help me complete this Polyglot Computer Use setup step: $taskTitle.\n'
        'Command to run:\n$command$notes\n'
        'Verify it succeeds and report back any output or token I should paste into Polyglot Settings.';
  }

  @override
  State<ComputerUseSettingsTab> createState() => _ComputerUseSettingsTabState();
}

final class _ComputerUseSettingsTabState extends State<ComputerUseSettingsTab> {
  final TextEditingController _blockedAppController = TextEditingController();
  late final TextEditingController _customCmdController;
  late final TextEditingController _customArgsController;
  late final TextEditingController _cuaSandboxController;
  late final TextEditingController _cuaDirectTargetController;
  late final TextEditingController _cuaDirectTokenController;
  bool _showWindowsScriptPreview = false;
  String? _notice;
  SettingsTone _noticeTone = SettingsTone.accent;
  late Listenable _mergedListenable;

  @override
  void initState() {
    super.initState();
    _mergedListenable = Listenable.merge([
      widget.settingsService,
      widget.computerUseService,
    ]);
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
  void didUpdateWidget(covariant ComputerUseSettingsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settingsService != widget.settingsService ||
        oldWidget.computerUseService != widget.computerUseService) {
      _mergedListenable = Listenable.merge([
        widget.settingsService,
        widget.computerUseService,
      ]);
    }
  }

  @override
  void dispose() {
    _blockedAppController.dispose();
    _customCmdController.dispose();
    _customArgsController.dispose();
    _cuaSandboxController.dispose();
    _cuaDirectTargetController.dispose();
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
    await widget.settingsService.setComputerUseCuaDirectToken(
      _cuaDirectTokenController.text,
    );
    if (!mounted) return;
    final mode = widget.settingsService.settings.computerUseCuaMode;
    final directBlank = _cuaDirectTargetController.text.trim().isEmpty;
    setState(() {
      _noticeTone = SettingsTone.success;
      _notice = mode == CuaConnectionMode.direct
          ? (directBlank
                ? 'Saved — CUA Direct will target this computer (127.0.0.1:3211).'
                : 'Saved — CUA Direct will target ${_cuaDirectTargetController.text.trim()}.')
          : 'Saved CUA Sandbox settings. Agents will use this virtual desktop on the next action.';
    });
  }

  Future<void> _copyCommand(String cmd, String description) async {
    await Clipboard.setData(ClipboardData(text: cmd));
    if (!mounted) return;
    setState(() {
      _noticeTone = SettingsTone.accent;
      _notice = 'Copied $description to your clipboard. Paste and run it in a terminal: $cmd';
    });
  }

  bool get _isMacPlatform =>
      widget.computerUseService.readiness?.platformLabel
          .toLowerCase()
          .contains('mac') ??
      Platform.isMacOS;

  Future<void> _copyBackendInstall(ComputerUseBackendPreset preset) async {
    final cmd = preset.installCommandFor(_isMacPlatform ? 'macos' : 'windows');
    await _copyCommand(cmd, '${preset.name} install command');
  }

  void _askAgentToInstallBackend(ComputerUseBackendPreset preset) {
    final cb = widget.onDraftAgentPrompt;
    if (cb == null) return;
    cb(
      ComputerUseSettingsTab.buildBackendSetupPrompt(
        preset,
        platform: _isMacPlatform ? 'macos' : 'windows',
      ),
    );
  }

  Future<void> _askAgentForWindowsAdminSetup() async {
    final cb = widget.onDraftAgentPrompt;
    if (cb == null) return;
    final scriptPath = await widget.computerUseService
        .generateWindowsElevatedSetupScript();
    final cmd =
        'powershell -NoProfile -ExecutionPolicy Bypass -File "$scriptPath"';
    cb(
      ComputerUseSettingsTab.buildCommandSetupPrompt(
        taskTitle: 'Install Windows Administrator-app uiAccess helper',
        command: cmd,
        extraNotes:
            'This script prompts UAC to build and locally sign polyglot-cu-helper.exe into Program Files\\Polyglot.',
      ),
    );
  }

  void _askAgentForMacSigningGuide() {
    final cb = widget.onDraftAgentPrompt;
    if (cb == null) return;
    cb(
      'Please help me create a local personal Code Signing certificate in macOS Keychain and sign Polyglot.app so macOS keeps Accessibility and Screen Recording permissions across updates:\n'
      'codesign --force --deep --sign "Polyglot Personal Dev" /Applications/Polyglot.app\n'
      'Guide me through any Keychain steps that require GUI confirmation and verify the signature with `codesign -dvv`.',
    );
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
      _notice = 'Saved custom desktop control tool.';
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
            'Copied the one-time Administrator setup command. Paste it into an Administrator PowerShell window to enable control of Admin apps.';
      });
      return;
    }
    if (item.id == 'mac_signing') {
      const guide =
          '1. Open Keychain Access → Certificate Assistant → Create a Certificate (Code Signing, Self-Signed Root).\n'
          '2. Sign Polyglot.app: codesign --force --deep --sign "Polyglot Personal Dev" /Applications/Polyglot.app\n'
          '3. Re-grant Accessibility & Screen Recording once; permissions now stay active across updates.';
      await Clipboard.setData(const ClipboardData(text: guide));
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.accent;
        _notice = 'Copied the macOS personal signing guide to your clipboard.';
      });
      return;
    }
    if (item.staleAfterSignatureChange &&
        (item.id == 'mac_accessibility' || item.id == 'mac_screen')) {
      await _resetAndOpenMacPermission(item.id);
      return;
    }
    await widget.computerUseService.openPermissionSettings(item.id);
  }

  Future<void> _resetAndOpenMacPermission(String checkId) async {
    await widget.computerUseService.resetAndOpenMacOsPermission(checkId);
    if (!mounted) return;
    final label = checkId == 'mac_screen' ? 'Screen Recording' : 'Accessibility';
    setState(() {
      _noticeTone = SettingsTone.accent;
      _notice = checkId == 'mac_screen'
          ? 'Cleared stale $label entry via tccutil and opened System Settings. Enable polyglot.app, then quit and reopen Polyglot.'
          : 'Cleared stale $label entry via tccutil and opened System Settings. Enable polyglot.app, then click Re-check.';
    });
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

  List<ComputerUseBackendId> _visibleBackendOptions({
    required bool isWindowsPlatform,
    required ComputerUseBackendId selected,
  }) {
    final options = <ComputerUseBackendId>[
      ComputerUseBackendId.auto,
      if (isWindowsPlatform)
        ComputerUseBackendId.terminator
      else
        ComputerUseBackendId.peekaboo,
      ComputerUseBackendId.cua,
      ComputerUseBackendId.builtin,
      ComputerUseBackendId.custom,
    ];
    if (!options.contains(selected)) {
      options.insert(2, selected);
    }
    return options;
  }

  String _chipLabelForBackend(ComputerUseBackendId id) => switch (id) {
    ComputerUseBackendId.auto => 'Automatic',
    ComputerUseBackendId.terminator => 'Terminator',
    ComputerUseBackendId.peekaboo => 'Peekaboo',
    ComputerUseBackendId.cua => 'CUA',
    ComputerUseBackendId.builtin => 'Built-in',
    ComputerUseBackendId.custom => 'Custom',
  };

  ComputerUseBackendDetection? _detectionFor(
    ComputerUseService cu,
    ComputerUseBackendId id,
  ) => cu.detectedBackends.where((d) => d.preset.id == id).firstOrNull;

  ComputerUseBackendPreset? _presetFor(ComputerUseBackendId id) =>
      ComputerUseBackendRegistry.presets
          .where((p) => p.id == id)
          .firstOrNull;

  String _friendlyBackendLabel(ComputerUseService cu) {
    final raw = cu.effectiveBackendLabel;
    if (raw == 'Built-in Fallback') return 'Built-in';
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final cu = widget.computerUseService;

    return ListenableBuilder(
      listenable: _mergedListenable,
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
            : cu.runState == ComputerUseRunState.active
            ? SettingsTone.accent
            : SettingsTone.success;
        final safetyLabel = cu.isEmergencyStopped
            ? 'STOPPED'
            : switch (cu.runState) {
                ComputerUseRunState.idle => 'READY',
                ComputerUseRunState.active => 'ACTIVE NOW',
                ComputerUseRunState.pausedByUser => 'PAUSED',
                ComputerUseRunState.emergencyStopped => 'STOPPED',
              };

        final visibleBackends = _visibleBackendOptions(
          isWindowsPlatform: isWindowsPlatform,
          selected: settings.computerUseBackend,
        );
        final activeMethodLabel = _friendlyBackendLabel(cu);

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

            // 1. Master Switch & Access Scope
            SettingsSectionCard(
              eyebrow: 'DESKTOP CONTROL',
              title: 'Computer Use',
              description: settings.computerUseEnabled
                  ? 'On — Agents can view your screen, click buttons, type text, and switch windows under the rules below. Start a new chat or reconnect for changes to take effect.'
                  : 'Off — Agents cannot see your screen or touch your mouse and keyboard. Turn this on to let agents handle desktop tasks for you.',
              trailing: SettingsToggleSwitch(
                value: settings.computerUseEnabled,
                onChanged: (v) => unawaited(
                  widget.settingsService.setComputerUseEnabled(v),
                ),
              ),
              child: AnimatedSize(
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                alignment: Alignment.topLeft,
                child: !settings.computerUseEnabled
                    ? const SizedBox.shrink()
                    : Container(
                        padding: const EdgeInsets.only(left: 12),
                        decoration: BoxDecoration(
                          border: Border(
                            left: BorderSide(
                              color: colors.borderSubtle.withValues(alpha: 0.8),
                              width: 2,
                            ),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SettingsToggleRow(
                              title: 'Allow chat agents to control desktop',
                              subtitle: settings.computerUseMcpEnabled
                                  ? 'On — Agents in new chats receive screen-view, click, scroll, and typing actions.'
                                  : 'Off — Chat agents cannot request desktop actions.',
                              value: settings.computerUseMcpEnabled,
                              onChanged: (v) => unawaited(
                                widget.settingsService
                                    .setComputerUseMcpEnabled(v),
                              ),
                            ),
                  const SettingsCardDivider(),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Which windows agents can control',
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 12.5,
                                weight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Decide whether agents only touch regular apps or can also control Administrator windows.',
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
                          (ComputerUseTier.standard, 'Normal Apps'),
                          (ComputerUseTier.elevated, 'Admin Apps Too'),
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
                              ? (cu.hasElevatedWindowsHelper
                                    ? 'Admin Apps Too — Agents can control both regular apps and Administrator windows (like Task Manager or Admin PowerShell).'
                                    : 'Admin Apps Too — Lets agents click and type inside Administrator windows after running a one-time Administrator setup below. Regular apps already work immediately.')
                              : 'Normal Apps — Works right away on browsers, editors, Notepad, and everyday apps. Administrator windows stay protected and cannot be clicked.')
                        : (isElevatedSelected
                              ? 'Admin Apps Too — Sign Polyglot.app with a personal Keychain certificate so macOS keeps your Screen Recording and Accessibility approvals after updates.'
                              : 'Normal Apps — Uses standard macOS Accessibility and Screen Recording permissions from System Settings.'),
                  ),
                  if (isElevatedSelected && isWindowsPlatform) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (widget.onDraftAgentPrompt != null)
                          SettingsButton(
                            key: const ValueKey<String>(
                              'ask-agent-win-uiaccess',
                            ),
                            label: 'Ask Agent to Set Up',
                            icon: Icons.auto_awesome_rounded,
                            variant: SettingsButtonVariant.primary,
                            compact: true,
                            tooltip:
                                'Fills your chat input with a ready-to-send setup prompt — just press Enter',
                            onTap: () =>
                                unawaited(_askAgentForWindowsAdminSetup()),
                          ),
                        SettingsButton(
                          label: 'Copy Admin Setup Command',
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
                        SettingsButton(
                          label: _showWindowsScriptPreview
                              ? 'Hide Setup Script'
                              : 'Inspect Setup Script',
                          icon: Icons.code_rounded,
                          variant: SettingsButtonVariant.quiet,
                          compact: true,
                          onTap: () => setState(
                            () => _showWindowsScriptPreview =
                                !_showWindowsScriptPreview,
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
                        ],
                      ),
                    ),
              ),
            ),

            const SizedBox(height: 16),

            // 2. How Agents Control Your Screen (Outcome-Driven Control Method)
            SettingsSectionCard(
              eyebrow: 'CONTROL METHOD',
              title: 'How Agents Control Your Screen',
              description:
                  'Pick whether agents control your current desktop directly or work inside a separate virtual desktop.',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SettingsStatusBadge(
                    label: cu.isExternalBackendConnected
                        ? '${activeMethodLabel.toUpperCase()} · CONNECTED'
                        : activeMethodLabel.toUpperCase(),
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
                    label: cu.isDetectingBackends ? 'Checking…' : 'Refresh',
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
                      for (final id in visibleBackends)
                        SettingsFilterChip(
                          label: _chipLabelForBackend(id),
                          selected: settings.computerUseBackend == id,
                          onTap: () => unawaited(
                            widget.settingsService.setComputerUseBackend(id),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _buildSelectedMethodSummary(
                    context,
                    colors,
                    settings: settings,
                    cu: cu,
                    isWindowsPlatform: isWindowsPlatform,
                  ),
                  if (settings.computerUseBackend ==
                      ComputerUseBackendId.auto) ...[
                    const SettingsCardDivider(),
                    Text(
                      'Installed tools on this computer',
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 11.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final id in <ComputerUseBackendId>[
                      if (isWindowsPlatform)
                        ComputerUseBackendId.terminator
                      else
                        ComputerUseBackendId.peekaboo,
                      ComputerUseBackendId.cua,
                    ])
                      if (_presetFor(id) != null)
                        _buildToolStatusRow(
                          context,
                          colors,
                          _presetFor(id)!,
                          _detectionFor(cu, id),
                          isLast: id == ComputerUseBackendId.cua,
                        ),
                  ],
                  if (settings.computerUseBackend ==
                      ComputerUseBackendId.cua) ...[
                    const SettingsCardDivider(),
                    _buildCuaDualModePanel(
                      context,
                      colors,
                      settings: settings,
                      cu: cu,
                    ),
                  ],
                  if (settings.computerUseBackend ==
                      ComputerUseBackendId.custom) ...[
                    const SettingsCardDivider(),
                    Text(
                      'Custom desktop tool',
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Polyglot starts this program automatically when an agent needs screen control and stops it when idle.',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11,
                        weight: FontWeight.w400,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: SettingsTextField(
                            controller: _customCmdController,
                            hintText: 'Program or command (e.g. npx, uvx)',
                            leadingIcon: Icons.terminal_rounded,
                            onSubmitted: (_) => unawaited(_saveCustomBackend()),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 3,
                          child: SettingsTextField(
                            controller: _customArgsController,
                            hintText: 'Options (optional, e.g. -y windows-mcp)',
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

            // 3. Safety & Staying in Control
            SettingsSectionCard(
              eyebrow: 'SAFETY',
              title: 'Stay in Control',
              description:
                  'A glowing border appears around your screen while an agent is acting. You can pause or stop it at any moment.',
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
                                'Instant stop shortcut',
                                style: PolyglotTypography.uiLabel(
                                  colors.textPrimary,
                                  size: 12,
                                  weight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Press from any app to stop the agent immediately and cancel pending clicks or typing.',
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
                    title: 'Ask me before clicking or typing',
                    subtitle: settings.computerUseRequireApproval
                        ? 'On — Polyglot asks for your approval before every mouse click, drag, key press, or scroll.'
                        : 'Off — Agents can click, scroll, and type continuously without pausing for each step.',
                    value: settings.computerUseRequireApproval,
                    onChanged: (v) => unawaited(
                      widget.settingsService.setComputerUseRequireApproval(v),
                    ),
                  ),
                  const SettingsCardDivider(),
                  SettingsToggleRow(
                    title: 'Pause automatically when I move the mouse',
                    subtitle: settings.computerUsePauseOnMouseMove
                        ? 'On — Moving your physical mouse immediately pauses the agent and hands control back to you.'
                        : 'Off — Moving your mouse will not interrupt an active agent action.',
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
                              ? 'Desktop control is paused. Click Resume when you want agents to act again.'
                              : cu.runState == ComputerUseRunState.active
                              ? 'An agent currently has control of the screen.'
                              : 'Cut off all desktop actions right away if something unexpected happens.',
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
                          label: 'Resume Control',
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

            // 4. Protected Apps (Privacy)
            SettingsSectionCard(
              eyebrow: 'PRIVACY',
              title: 'Apps Agents Can Never Touch',
              description:
                  'Agents cannot see, click, or type into any app listed below. If one is open in front, desktop actions are blocked automatically.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (settings.computerUseBlockedApps.isEmpty)
                    Text(
                      'No protected apps added yet.',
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
                              'App name to protect (e.g. 1Password, Banking)',
                          leadingIcon: Icons.block_rounded,
                          onSubmitted: (_) => unawaited(_addBlockedApp()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SettingsButton(
                        label: 'Add App',
                        icon: Icons.add_rounded,
                        variant: SettingsButtonVariant.secondary,
                        onTap: () => unawaited(_addBlockedApp()),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // 5. System Check & Quick Test
            SettingsSectionCard(
              eyebrow: 'SYSTEM CHECK',
              title: 'Permissions & Quick Test',
              description: report == null
                  ? 'Run Quick Test to confirm Polyglot can safely read your open windows without clicking anything.'
                  : (report.isStandardReady
                        ? 'Your computer is ready for desktop control. Run Quick Test to see which open windows agents can detect.'
                        : 'Grant the missing permissions below so agents can see and interact with your desktop.'),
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
                    label: cu.isRunningSelfTest ? 'Testing…' : 'Quick Test',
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
                      _buildFriendlyCheckItem(
                        context,
                        colors,
                        report.checks[i],
                        isLast: i == report.checks.length - 1,
                      ),
                  if (report != null &&
                      report.checks.any(
                        (c) =>
                            (c.id == 'mac_accessibility' ||
                                c.id == 'mac_screen') &&
                            c.status == ComputerUseCheckStatus.needsAction,
                      )) ...[
                    const SizedBox(height: 8),
                    Builder(
                      builder: (context) {
                        final hasStale = report.checks.any(
                          (c) => c.staleAfterSignatureChange,
                        );
                        final hasAdHocRisk = report.checks.any(
                          (c) => c.adHocSignatureRisk,
                        );
                        final warnColor = context.isDark
                            ? const Color(0xFFF59E0B)
                            : const Color(0xFFD97706);
                        final showMismatchHint = hasStale || hasAdHocRisk;
                        return Container(
                          key: const ValueKey<String>(
                            'mac-tcc-permission-guidance-banner',
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: showMismatchHint
                                ? warnColor.withValues(
                                    alpha: context.isDark ? 0.10 : 0.08,
                                  )
                                : colors.bgCanvas,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: showMismatchHint
                                  ? warnColor.withValues(alpha: 0.42)
                                  : colors.borderSubtle.withValues(alpha: 0.7),
                            ),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Icon(
                                showMismatchHint
                                    ? Icons.sync_problem_rounded
                                    : Icons.info_outline_rounded,
                                size: 15,
                                color: showMismatchHint
                                    ? warnColor
                                    : colors.accentPrimary,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  hasStale
                                      ? 'System Settings still shows polyglot.app switched ON? That toggle is bound to an older build signature after updating/reinstalling. Use "Reset & Re-open" above (or remove polyglot.app with "-" and re-add with "+") to bind the new build.'
                                      : (hasAdHocRisk
                                            ? 'Already toggled ON in macOS System Settings? Local ad-hoc builds get a new code signature after each reinstall, so an old ON toggle no longer matches. Click "Reset Stale" on the row above (or "-" then "+" in System Settings) to re-bind.'
                                            : 'Not seeing polyglot.app in System Settings? Click "+" at the bottom of the Accessibility / Screen Recording list, select /Applications/polyglot.app (or drag it in from Finder), and toggle it on. Screen Recording takes effect after quitting and reopening Polyglot.'),
                                  style: PolyglotTypography.uiLabel(
                                    colors.textSecondary,
                                    size: 11,
                                    weight: FontWeight.w400,
                                  ).copyWith(height: 1.35),
                                ),
                              ),
                              const SizedBox(width: 10),
                              SettingsButton(
                                label: 'Reveal App',
                                icon: Icons.folder_open_rounded,
                                variant: SettingsButtonVariant.secondary,
                                compact: true,
                                onTap: () => unawaited(
                                  widget.computerUseService
                                      .openPermissionSettings('mac_reveal_app'),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                  if (cu.lastDiscoveredWindows.isNotEmpty) ...[
                    const SettingsCardDivider(),
                    Row(
                      children: [
                        Text(
                          'QUICK TEST PASSED',
                          style: PolyglotTypography.monoBadge(
                            colors.textMuted,
                            size: 10,
                          ),
                        ),
                        const SizedBox(width: 8),
                        SettingsStatusBadge(
                          label:
                              '${cu.lastDiscoveredWindows.length} OPEN WINDOWS FOUND',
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
                            tooltip:
                                '${w.processName}${w.isElevated ? ' [Admin]' : ''}: ${w.title}',
                            mono: true,
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildSelectedMethodSummary(
    BuildContext context,
    PolyglotColors colors, {
    required AppSettings settings,
    required ComputerUseService cu,
    required bool isWindowsPlatform,
  }) {
    final selected = settings.computerUseBackend;
    final activeName = _friendlyBackendLabel(cu);

    if (selected == ComputerUseBackendId.auto) {
      return SettingsNoticeBanner(
        tone: SettingsTone.neutral,
        icon: Icons.auto_awesome_outlined,
        message:
            'Automatic — Uses the best installed tool ($activeName) and falls back to Built-in controls if none are installed.',
      );
    }

    if (selected == ComputerUseBackendId.builtin) {
      return const SettingsNoticeBanner(
        tone: SettingsTone.neutral,
        icon: Icons.desktop_windows_outlined,
        message:
            'Built-in — Works right away with zero extra installs. Great for simple clicks, typing, and window switching.',
      );
    }

    if (selected == ComputerUseBackendId.custom) {
      return const SettingsNoticeBanner(
        tone: SettingsTone.neutral,
        icon: Icons.extension_outlined,
        message:
            'Custom — Delegates clicks, screenshots, and typing to your own desktop automation tool configured below.',
      );
    }

    final preset = _presetFor(selected);
    final det = _detectionFor(cu, selected);
    if (preset == null) return const SizedBox.shrink();

    final summaryText = switch (selected) {
      ComputerUseBackendId.terminator =>
        'Terminator — Fast, accurate control of your live Windows apps by reading real buttons, menus, and text fields.',
      ComputerUseBackendId.peekaboo =>
        'Peekaboo — Fast, accurate control of your live macOS apps with native screen capture and button detection.',
      ComputerUseBackendId.cua =>
        'CUA — Run agents inside a separate virtual desktop (so they don\'t move your mouse) or connect directly to a remote or local CUA desktop.',
      _ => preset.tagline,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsNoticeBanner(
          tone: det?.isRunnable == false
              ? SettingsTone.warning
              : SettingsTone.neutral,
          icon: selected == ComputerUseBackendId.cua
              ? Icons.layers_outlined
              : Icons.touch_app_outlined,
          message: summaryText,
        ),
        const SizedBox(height: 8),
        _buildToolStatusRow(context, colors, preset, det, isLast: true),
      ],
    );
  }

  Widget _buildCuaDualModePanel(
    BuildContext context,
    PolyglotColors colors, {
    required AppSettings settings,
    required ComputerUseService cu,
  }) {
    final isSandbox = settings.computerUseCuaMode == CuaConnectionMode.sandbox;

    return Column(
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
                    'Where CUA Runs',
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12,
                      weight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Choose an isolated virtual desktop or connect directly to a real computer.',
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
        const SizedBox(height: 8),
        SettingsNoticeBanner(
          tone: SettingsTone.neutral,
          icon: isSandbox ? Icons.inventory_2_outlined : Icons.computer_rounded,
          message: isSandbox
              ? 'Sandbox — Agents work inside a separate container or VM desktop without moving your mouse or interrupting your apps.'
              : 'Direct — Controls this computer by default (leave target blank). Run the 1-time local setup command below so CUA can accept desktop actions on this PC.',
        ),
        const SizedBox(height: 10),
        if (isSandbox) ...[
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
                    ? 'Searching…'
                    : 'Find Sandboxes',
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
              if (widget.onDraftAgentPrompt != null)
                SettingsButton(
                  key: const ValueKey<String>('ask-agent-cua-sandbox'),
                  label: 'Ask Agent',
                  icon: Icons.auto_awesome_rounded,
                  variant: SettingsButtonVariant.secondary,
                  compact: true,
                  tooltip:
                      'Fills your chat input to let your agent create the CUA sandbox — just press Enter',
                  onTap: () {
                    final sbName = _cuaSandboxController.text.trim().isEmpty
                        ? 'dev'
                        : _cuaSandboxController.text.trim();
                    widget.onDraftAgentPrompt!(
                      ComputerUseSettingsTab.buildCommandSetupPrompt(
                        taskTitle: 'Create CUA Linux sandbox "$sbName"',
                        command: 'cua sb create linux --name $sbName',
                        extraNotes:
                            'If the `cua` CLI is not installed yet, install it first before creating the sandbox.',
                      ),
                    );
                  },
                ),
              SettingsButton(
                label: 'Copy Command to Create Sandbox',
                icon: PolyglotIcons.copy,
                variant: SettingsButtonVariant.secondary,
                compact: true,
                onTap: () => unawaited(
                  _copyCommand(
                    'cua sb create linux --name dev',
                    'create sandbox command',
                  ),
                ),
              ),
              for (final target in cu.discoveredCuaTargets)
                SettingsFilterChip(
                  label: target,
                  mono: true,
                  selected: settings.computerUseCuaSandboxName == target,
                  onTap: () {
                    _cuaSandboxController.text = target;
                    unawaited(
                      widget.settingsService.setComputerUseCuaSandboxName(
                        target,
                      ),
                    );
                  },
                ),
            ],
          ),
        ] else ...[
          Text(
            'Target computer (optional — leave blank for this PC)',
            style: PolyglotTypography.uiLabel(
              colors.textSecondary,
              size: 11,
              weight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 5),
          SettingsTextField(
            controller: _cuaDirectTargetController,
            hintText:
                'Leave blank for this PC (127.0.0.1:3211), or enter another machine\'s IP:port',
            leadingIcon: Icons.computer_rounded,
            mono: true,
            onSubmitted: (_) => unawaited(_saveCuaConfig()),
          ),
          const SizedBox(height: 10),
          Text(
            'Access token (optional — paste only if CUA setup prints one)',
            style: PolyglotTypography.uiLabel(
              colors.textSecondary,
              size: 11,
              weight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              Expanded(
                child: SettingsTextField(
                  controller: _cuaDirectTokenController,
                  hintText: 'Paste token here if shown (kept private)',
                  leadingIcon: Icons.key_rounded,
                  mono: true,
                  obscureText: true,
                  onSubmitted: (_) => unawaited(_saveCuaConfig()),
                ),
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
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (widget.onDraftAgentPrompt != null)
                SettingsButton(
                  key: const ValueKey<String>('ask-agent-cua-direct'),
                  label: 'Ask Agent',
                  icon: Icons.auto_awesome_rounded,
                  variant: SettingsButtonVariant.secondary,
                  compact: true,
                  tooltip:
                      'Fills your chat input to let your agent run CUA local host setup — just press Enter',
                  onTap: () {
                    widget.onDraftAgentPrompt!(
                      ComputerUseSettingsTab.buildCommandSetupPrompt(
                        taskTitle: 'Run 1-time local CUA Direct host setup',
                        command:
                            'cua host setup --direct 127.0.0.1:3211 --share desktop',
                        extraNotes:
                            'If the `cua` CLI is missing, install it first. Print any access token so I can paste it into Polyglot Settings.',
                      ),
                    );
                  },
                ),
              SettingsButton(
                label: 'Copy 1-Time Local Setup Command',
                icon: PolyglotIcons.copy,
                variant: SettingsButtonVariant.secondary,
                compact: true,
                onTap: () => unawaited(
                  _copyCommand(
                    'cua host setup --direct 127.0.0.1:3211 --share desktop',
                    '1-time local CUA setup command (paste token above if printed)',
                  ),
                ),
              ),
              SettingsButton(
                label: cu.isDiscoveringCuaTargets
                    ? 'Searching…'
                    : 'Find Targets',
                icon: Icons.search_rounded,
                variant: SettingsButtonVariant.quiet,
                compact: true,
                loading: cu.isDiscoveringCuaTargets,
                onTap: cu.isDiscoveringCuaTargets
                    ? null
                    : () => unawaited(cu.discoverCuaTargets()),
              ),
              for (final target in cu.discoveredCuaTargets)
                SettingsFilterChip(
                  label: target,
                  mono: true,
                  selected: settings.computerUseCuaDirectTarget == target,
                  onTap: () {
                    _cuaDirectTargetController.text = target;
                    unawaited(
                      widget.settingsService.setComputerUseCuaDirectTarget(
                        target,
                      ),
                    );
                  },
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildToolStatusRow(
    BuildContext context,
    PolyglotColors colors,
    ComputerUseBackendPreset preset,
    ComputerUseBackendDetection? detection, {
    required bool isLast,
  }) {
    final status = detection?.status;
    final (String badgeLabel, SettingsTone badgeTone, String statusCopy) =
        switch (status) {
          ComputerUseBackendStatus.installed => (
            'READY',
            SettingsTone.success,
            'Installed and ready to start automatically when needed.',
          ),
          ComputerUseBackendStatus.runnableViaNpx => (
            'ON DEMAND',
            SettingsTone.accent,
            'Runs automatically when needed. Install locally for faster startup.',
          ),
          ComputerUseBackendStatus.unsupportedPlatform => (
            'NOT FOR THIS OS',
            SettingsTone.neutral,
            'Available on another operating system.',
          ),
          ComputerUseBackendStatus.notInstalled || null => (
            'NOT INSTALLED',
            SettingsTone.warning,
            'Install once in your terminal, then click Refresh.',
          ),
        };
    final showInstallButton =
        status != ComputerUseBackendStatus.installed &&
        status != ComputerUseBackendStatus.unsupportedPlatform;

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
                      label: badgeLabel,
                      tone: badgeTone,
                      showDot: status == ComputerUseBackendStatus.installed,
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  statusCopy,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11,
                    weight: FontWeight.w400,
                  ).copyWith(height: 1.35),
                ),
              ],
            ),
          ),
          if (showInstallButton) ...[
            const SizedBox(width: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (widget.onDraftAgentPrompt != null)
                  SettingsButton(
                    key: ValueKey<String>(
                      'ask-agent-install-${preset.id.wireValue}',
                    ),
                    label: 'Ask Agent',
                    icon: Icons.auto_awesome_rounded,
                    variant: SettingsButtonVariant.secondary,
                    compact: true,
                    tooltip:
                        'Pre-fills your chat input so your agent installs ${preset.name} in one Enter',
                    onTap: () => _askAgentToInstallBackend(preset),
                  ),
                SettingsButton(
                  key: ValueKey<String>(
                    'copy-install-${preset.id.wireValue}',
                  ),
                  label: 'Copy Install',
                  icon: PolyglotIcons.copy,
                  variant: widget.onDraftAgentPrompt != null
                      ? SettingsButtonVariant.quiet
                      : SettingsButtonVariant.secondary,
                  compact: true,
                  onTap: () => unawaited(_copyBackendInstall(preset)),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  (String title, String detail, String? actionLabel) _friendlyCheckCopy(
    ComputerUseCheckItem item,
  ) {
    final granted = item.status == ComputerUseCheckStatus.granted;
    return switch (item.id) {
      'win_uia' => (
        'Read buttons & menus',
        granted
            ? 'Ready — agents can inspect everyday desktop apps without extra popups.'
            : 'Could not verify Windows app inspection. Click Re-check after checking PowerShell.',
        null,
      ),
      'win_dpi' => (
        'Multi-monitor click accuracy',
        'Ready — click positions stay accurate across different screen scales and monitors.',
        null,
      ),
      'win_capture_input' => (
        'Screen view, clicking & typing',
        'Ready — works right away on browsers, editors, Notepad, and regular apps.',
        null,
      ),
      'win_uiaccess' => (
        'Administrator apps (optional)',
        granted
            ? 'Ready — agents can also click and type inside Administrator windows.'
            : 'Optional — only needed if you want agents to control Administrator windows like Task Manager.',
        granted ? null : 'Copy Setup Command',
      ),
      'mac_sandbox' => (
        'Desktop automation access',
        'Ready — Polyglot is configured to request macOS screen and app control.',
        null,
      ),
      'mac_accessibility' => (
        item.staleAfterSignatureChange
            ? 'Accessibility permission · Outdated after update'
            : 'Accessibility permission',
        granted
            ? 'Granted — agents can read app buttons and send clicks or keystrokes.'
            : (item.staleAfterSignatureChange
                  ? 'System Settings may still show polyglot.app toggled ON for an older build signature. Click Reset & Re-open to clear the stale entry, then toggle Polyglot back on.'
                  : 'Needed so agents can click buttons and type into macOS apps. Click Open Accessibility to register Polyglot, then enable polyglot.app (or click "+" to add it).'),
        granted
            ? null
            : (item.staleAfterSignatureChange
                  ? 'Reset & Re-open'
                  : 'Open Accessibility'),
      ),
      'mac_screen' => (
        item.staleAfterSignatureChange
            ? 'Screen Recording permission · Outdated after update'
            : 'Screen Recording permission',
        granted
            ? 'Granted — agents can view screenshots of your open windows.'
            : (item.staleAfterSignatureChange
                  ? 'System Settings may still show polyglot.app toggled ON for an older build signature. Click Reset & Re-open to clear the stale entry, enable Polyglot, then reopen Polyglot.'
                  : 'Needed so agents can see your screen and open windows. Click Open Screen Recording, enable polyglot.app (or click "+" to add it), then reopen Polyglot.'),
        granted
            ? null
            : (item.staleAfterSignatureChange
                  ? 'Reset & Re-open'
                  : 'Open Screen Recording'),
      ),
      'mac_signing' => (
        'Keep permissions after updates (optional)',
        granted
            ? 'Ready — your macOS permissions stay active across app updates.'
            : 'Optional — sign local builds once so macOS does not ask for permissions again after updates.',
        granted ? null : 'Copy Signing Guide',
      ),
      _ => (item.title, item.detail, item.actionLabel),
    };
  }

  Widget _buildFriendlyCheckItem(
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
    final (title, detail, actionLabel) = _friendlyCheckCopy(item);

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
                  title,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11,
                    weight: FontWeight.w400,
                  ).copyWith(height: 1.35),
                ),
              ],
            ),
          ),
          if (actionLabel != null) ...[
            if (widget.onDraftAgentPrompt != null &&
                (item.id == 'win_uiaccess' || item.id == 'mac_signing')) ...[
              const SizedBox(width: 8),
              SettingsButton(
                key: ValueKey<String>('ask-agent-check-${item.id}'),
                label: 'Ask Agent',
                icon: Icons.auto_awesome_rounded,
                variant: SettingsButtonVariant.secondary,
                compact: true,
                tooltip:
                    'Pre-fills your chat input with a setup prompt — just press Enter',
                onTap: () {
                  if (item.id == 'win_uiaccess') {
                    unawaited(_askAgentForWindowsAdminSetup());
                  } else {
                    _askAgentForMacSigningGuide();
                  }
                },
              ),
            ],
            if (!item.staleAfterSignatureChange &&
                item.adHocSignatureRisk &&
                (item.id == 'mac_accessibility' || item.id == 'mac_screen')) ...[
              const SizedBox(width: 8),
              SettingsButton(
                key: ValueKey<String>('reset-stale-${item.id}'),
                label: 'Reset Stale',
                icon: Icons.refresh_rounded,
                variant: SettingsButtonVariant.secondary,
                compact: true,
                onTap: () => unawaited(_resetAndOpenMacPermission(item.id)),
              ),
            ],
            const SizedBox(width: 8),
            SettingsButton(
              key: ValueKey<String>('action-${item.id}'),
              label: actionLabel,
              icon: item.staleAfterSignatureChange
                  ? Icons.refresh_rounded
                  : Icons.arrow_forward_rounded,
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
