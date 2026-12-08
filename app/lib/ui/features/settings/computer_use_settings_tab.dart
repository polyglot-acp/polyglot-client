import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/computer_use_engine.dart';
import '../../../infra/cu_backend_presets.dart';
import '../../../l10n/l10n.dart';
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
    final l10n = context.l10n;
    final mode = widget.settingsService.settings.computerUseCuaMode;
    final directBlank = _cuaDirectTargetController.text.trim().isEmpty;
    setState(() {
      _noticeTone = SettingsTone.success;
      _notice = mode == CuaConnectionMode.direct
          ? (directBlank
                ? l10n.cuNoticeCuaDirectLocal
                : l10n.cuNoticeCuaDirectTarget(
                    _cuaDirectTargetController.text.trim(),
                  ))
          : l10n.cuNoticeCuaSandboxSaved;
    });
  }

  Future<void> _copyCommand(String cmd, String description) async {
    await Clipboard.setData(ClipboardData(text: cmd));
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _noticeTone = SettingsTone.accent;
      _notice = l10n.browserNoticeCopiedCmd(description, cmd);
    });
  }

  bool get _isMacPlatform =>
      widget.computerUseService.readiness?.platformLabel
          .toLowerCase()
          .contains('mac') ??
      Platform.isMacOS;

  Future<void> _copyBackendInstall(ComputerUseBackendPreset preset) async {
    final cmd = preset.installCommandFor(_isMacPlatform ? 'macos' : 'windows');
    await _copyCommand(cmd, context.l10n.cuToolInstallDesc(preset.name));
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
    final l10n = context.l10n;
    setState(() {
      _noticeTone = SettingsTone.success;
      _notice = l10n.cuNoticeCustomSaved;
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
      final l10n = context.l10n;
      setState(() {
        _showWindowsScriptPreview = true;
        _noticeTone = SettingsTone.success;
        _notice = l10n.cuNoticeAdminCmdCopied;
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
      final l10n = context.l10n;
      setState(() {
        _noticeTone = SettingsTone.accent;
        _notice = l10n.cuNoticeMacSigningCopied;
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
    final l10n = context.l10n;
    final label = checkId == 'mac_screen'
        ? l10n.cuPermScreenRecording
        : l10n.cuPermAccessibility;
    setState(() {
      _noticeTone = SettingsTone.accent;
      _notice = checkId == 'mac_screen'
          ? l10n.cuNoticeTccClearedReopen(label)
          : l10n.cuNoticeTccClearedRecheck(label);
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

  String _chipLabelForBackend(
    AppLocalizations l10n,
    ComputerUseBackendId id,
  ) => switch (id) {
    ComputerUseBackendId.auto => l10n.cuBackendAutomatic,
    ComputerUseBackendId.terminator => 'Terminator',
    ComputerUseBackendId.peekaboo => 'Peekaboo',
    ComputerUseBackendId.cua => 'CUA',
    ComputerUseBackendId.builtin => l10n.cuBackendBuiltIn,
    ComputerUseBackendId.custom => l10n.commonCustom,
  };

  ComputerUseBackendDetection? _detectionFor(
    ComputerUseService cu,
    ComputerUseBackendId id,
  ) => cu.detectedBackends.where((d) => d.preset.id == id).firstOrNull;

  ComputerUseBackendPreset? _presetFor(ComputerUseBackendId id) =>
      ComputerUseBackendRegistry.presets
          .where((p) => p.id == id)
          .firstOrNull;

  String _friendlyBackendLabel(AppLocalizations l10n, ComputerUseService cu) {
    final raw = cu.effectiveBackendLabel;
    if (raw == 'Built-in Fallback') return l10n.cuBackendBuiltIn;
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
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
            ? l10n.cuBadgeStopped
            : switch (cu.runState) {
                ComputerUseRunState.idle => l10n.cuBadgeReady,
                ComputerUseRunState.active => l10n.cuBadgeActiveNow,
                ComputerUseRunState.pausedByUser => l10n.cuBadgePaused,
                ComputerUseRunState.emergencyStopped => l10n.cuBadgeStopped,
              };

        final visibleBackends = _visibleBackendOptions(
          isWindowsPlatform: isWindowsPlatform,
          selected: settings.computerUseBackend,
        );
        final activeMethodLabel = _friendlyBackendLabel(l10n, cu);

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
              eyebrow: l10n.cuEyebrowDesktopControl,
              title: l10n.cuTitle,
              description: settings.computerUseEnabled
                  ? l10n.cuDescOn
                  : l10n.cuDescOff,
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
                              title: l10n.cuAllowAgentsTitle,
                              subtitle: settings.computerUseMcpEnabled
                                  ? l10n.cuAllowAgentsSubtitleOn
                                  : l10n.cuAllowAgentsSubtitleOff,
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
                              l10n.cuScopeTitle,
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 12.5,
                                weight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              l10n.cuScopeSubtitle,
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
                        items: [
                          (ComputerUseTier.standard, l10n.cuScopeNormalApps),
                          (ComputerUseTier.elevated, l10n.cuScopeAdminAppsToo),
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
                                    ? l10n.cuScopeWinAdminReady
                                    : l10n.cuScopeWinAdminMissing)
                              : l10n.cuScopeWinNormal)
                        : (isElevatedSelected
                              ? l10n.cuScopeMacElevated
                              : l10n.cuScopeMacNormal),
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
                            label: l10n.browserAskAgentSetup,
                            icon: Icons.auto_awesome_rounded,
                            variant: SettingsButtonVariant.primary,
                            compact: true,
                            tooltip: l10n.cuAskAgentSetupTooltip,
                            onTap: () =>
                                unawaited(_askAgentForWindowsAdminSetup()),
                          ),
                        SettingsButton(
                          label: l10n.cuCopyAdminSetupCmd,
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
                              ? l10n.cuHideSetupScript
                              : l10n.cuInspectSetupScript,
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
              eyebrow: l10n.cuEyebrowMethod,
              title: l10n.cuMethodTitle,
              description: l10n.cuMethodDesc,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SettingsStatusBadge(
                    label: cu.isExternalBackendConnected
                        ? l10n.cuMethodConnectedBadge(
                            activeMethodLabel.toUpperCase(),
                          )
                        : activeMethodLabel.toUpperCase(),
                    tone: cu.isExternalBackendConnected
                        ? SettingsTone.success
                        : SettingsTone.accent,
                    showDot: true,
                  ),
                  const SizedBox(width: 6),
                  if (cu.isExternalBackendConnected) ...[
                    SettingsButton(
                      label: l10n.commonDisconnect,
                      icon: Icons.link_off_rounded,
                      variant: SettingsButtonVariant.secondary,
                      compact: true,
                      onTap: () => unawaited(cu.disconnectExternalBackend()),
                    ),
                    const SizedBox(width: 6),
                  ],
                  SettingsButton(
                    label: cu.isDetectingBackends
                        ? l10n.commonChecking
                        : l10n.commonRefresh,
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
                          label: _chipLabelForBackend(l10n, id),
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
                      l10n.cuInstalledToolsHeading,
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
                      l10n.cuCustomToolTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.cuCustomToolDesc,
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
                            hintText: l10n.cuCustomToolCmdHint,
                            leadingIcon: Icons.terminal_rounded,
                            onSubmitted: (_) => unawaited(_saveCustomBackend()),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 3,
                          child: SettingsTextField(
                            controller: _customArgsController,
                            hintText: l10n.cuCustomToolArgsHint,
                            onSubmitted: (_) => unawaited(_saveCustomBackend()),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SettingsButton(
                          label: l10n.commonSave,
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
              eyebrow: l10n.cuEyebrowSafety,
              title: l10n.cuSafetyTitle,
              description: l10n.cuSafetyDesc,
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
                                l10n.cuInstantStopTitle,
                                style: PolyglotTypography.uiLabel(
                                  colors.textPrimary,
                                  size: 12,
                                  weight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                l10n.cuInstantStopDesc,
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
                    title: l10n.cuAskBeforeActionTitle,
                    subtitle: settings.computerUseRequireApproval
                        ? l10n.cuAskBeforeActionSubtitleOn
                        : l10n.cuAskBeforeActionSubtitleOff,
                    value: settings.computerUseRequireApproval,
                    onChanged: (v) => unawaited(
                      widget.settingsService.setComputerUseRequireApproval(v),
                    ),
                  ),
                  const SettingsCardDivider(),
                  SettingsToggleRow(
                    title: l10n.cuPauseOnMouseTitle,
                    subtitle: settings.computerUsePauseOnMouseMove
                        ? l10n.cuPauseOnMouseSubtitleOn
                        : l10n.cuPauseOnMouseSubtitleOff,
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
                              ? l10n.cuSafetyPausedText
                              : cu.runState == ComputerUseRunState.active
                              ? l10n.cuSafetyActiveText
                              : l10n.cuSafetyIdleText,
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
                          label: l10n.cuResumeControl,
                          icon: Icons.play_arrow_rounded,
                          variant: SettingsButtonVariant.primary,
                          onTap: cu.clearStopAndResume,
                        )
                      else ...[
                        if (cu.runState == ComputerUseRunState.active) ...[
                          SettingsButton(
                            label: l10n.cuReleaseControl,
                            icon: Icons.check_circle_outline_rounded,
                            variant: SettingsButtonVariant.secondary,
                            onTap: () => unawaited(cu.releaseActiveControl()),
                          ),
                          const SizedBox(width: 8),
                        ],
                        SettingsButton(
                          label: l10n.cuEmergencyStop,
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
              eyebrow: l10n.cuEyebrowPrivacy,
              title: l10n.cuPrivacyTitle,
              description: l10n.cuPrivacyDesc,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (settings.computerUseBlockedApps.isEmpty)
                    Text(
                      l10n.cuNoProtectedApps,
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
                          hintText: l10n.cuAddAppHint,
                          leadingIcon: Icons.block_rounded,
                          onSubmitted: (_) => unawaited(_addBlockedApp()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SettingsButton(
                        label: l10n.cuAddAppButton,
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
              eyebrow: l10n.cuEyebrowSystemCheck,
              title: l10n.cuSystemCheckTitle,
              description: report == null
                  ? l10n.cuSystemCheckDescInitial
                  : (report.isStandardReady
                        ? l10n.cuSystemCheckDescReady
                        : l10n.cuSystemCheckDescMissing),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SettingsButton(
                    label: cu.isChecking
                        ? l10n.commonChecking
                        : l10n.commonRecheck,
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
                    label: cu.isRunningSelfTest
                        ? l10n.commonTesting
                        : l10n.cuQuickTestButton,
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
                                      ? l10n.cuMacGuidanceStale
                                      : (hasAdHocRisk
                                            ? l10n.cuMacGuidanceAdHoc
                                            : l10n.cuMacGuidanceDefault),
                                  style: PolyglotTypography.uiLabel(
                                    colors.textSecondary,
                                    size: 11,
                                    weight: FontWeight.w400,
                                  ).copyWith(height: 1.35),
                                ),
                              ),
                              const SizedBox(width: 10),
                              SettingsButton(
                                label: l10n.cuRevealApp,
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
                          l10n.cuQuickTestPassed,
                          style: PolyglotTypography.monoBadge(
                            colors.textMuted,
                            size: 10,
                          ),
                        ),
                        const SizedBox(width: 8),
                        SettingsStatusBadge(
                          label: l10n.cuOpenWindowsFound(
                            cu.lastDiscoveredWindows.length,
                          ),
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
                                '${w.processName}${w.isElevated ? l10n.cuAdminWindowTag : ''}: ${w.title}',
                            tooltip:
                                '${w.processName}${w.isElevated ? l10n.cuAdminWindowTag : ''}: ${w.title}',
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
    final l10n = context.l10n;
    final selected = settings.computerUseBackend;
    final activeName = _friendlyBackendLabel(l10n, cu);

    if (selected == ComputerUseBackendId.auto) {
      return SettingsNoticeBanner(
        tone: SettingsTone.neutral,
        icon: Icons.auto_awesome_outlined,
        message: l10n.cuSummaryAuto(activeName),
      );
    }

    if (selected == ComputerUseBackendId.builtin) {
      return SettingsNoticeBanner(
        tone: SettingsTone.neutral,
        icon: Icons.desktop_windows_outlined,
        message: l10n.cuSummaryBuiltIn,
      );
    }

    if (selected == ComputerUseBackendId.custom) {
      return SettingsNoticeBanner(
        tone: SettingsTone.neutral,
        icon: Icons.extension_outlined,
        message: l10n.cuSummaryCustom,
      );
    }

    final preset = _presetFor(selected);
    final det = _detectionFor(cu, selected);
    if (preset == null) return const SizedBox.shrink();

    final summaryText = switch (selected) {
      ComputerUseBackendId.terminator => l10n.cuSummaryTerminator,
      ComputerUseBackendId.peekaboo => l10n.cuSummaryPeekaboo,
      ComputerUseBackendId.cua => l10n.cuSummaryCua,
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
    final l10n = context.l10n;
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
                    l10n.cuCuaWhereRuns,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12,
                      weight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l10n.cuCuaWhereRunsDesc,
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
              items: [
                (CuaConnectionMode.sandbox, l10n.cuCuaSandbox),
                (CuaConnectionMode.direct, l10n.cuCuaDirect),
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
          message: isSandbox ? l10n.cuCuaSandboxDesc : l10n.cuCuaDirectDesc,
        ),
        const SizedBox(height: 10),
        if (isSandbox) ...[
          Row(
            children: [
              Expanded(
                child: SettingsTextField(
                  controller: _cuaSandboxController,
                  hintText: l10n.cuCuaSandboxHint,
                  leadingIcon: Icons.inventory_2_outlined,
                  mono: true,
                  onSubmitted: (_) => unawaited(_saveCuaConfig()),
                ),
              ),
              const SizedBox(width: 8),
              SettingsButton(
                label: cu.isDiscoveringCuaTargets
                    ? l10n.commonSearching
                    : l10n.cuCuaFindSandboxes,
                icon: Icons.search_rounded,
                variant: SettingsButtonVariant.secondary,
                loading: cu.isDiscoveringCuaTargets,
                onTap: cu.isDiscoveringCuaTargets
                    ? null
                    : () => unawaited(cu.discoverCuaTargets()),
              ),
              const SizedBox(width: 8),
              SettingsButton(
                label: l10n.commonSave,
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
                  label: l10n.commonAskAgent,
                  icon: Icons.auto_awesome_rounded,
                  variant: SettingsButtonVariant.secondary,
                  compact: true,
                  tooltip: l10n.cuCuaAskCreateSandboxTooltip,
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
                label: l10n.cuCuaCopyCreateSandbox,
                icon: PolyglotIcons.copy,
                variant: SettingsButtonVariant.secondary,
                compact: true,
                onTap: () => unawaited(
                  _copyCommand(
                    'cua sb create linux --name dev',
                    l10n.cuCuaCreateSandboxDesc,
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
            l10n.cuCuaTargetLabel,
            style: PolyglotTypography.uiLabel(
              colors.textSecondary,
              size: 11,
              weight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 5),
          SettingsTextField(
            controller: _cuaDirectTargetController,
            hintText: l10n.cuCuaTargetHint,
            leadingIcon: Icons.computer_rounded,
            mono: true,
            onSubmitted: (_) => unawaited(_saveCuaConfig()),
          ),
          const SizedBox(height: 10),
          Text(
            l10n.cuCuaTokenLabel,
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
                  hintText: l10n.cuCuaTokenHint,
                  leadingIcon: Icons.key_rounded,
                  mono: true,
                  obscureText: true,
                  onSubmitted: (_) => unawaited(_saveCuaConfig()),
                ),
              ),
              const SizedBox(width: 8),
              SettingsButton(
                label: l10n.commonSave,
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
                  label: l10n.commonAskAgent,
                  icon: Icons.auto_awesome_rounded,
                  variant: SettingsButtonVariant.secondary,
                  compact: true,
                  tooltip: l10n.cuCuaAskLocalSetupTooltip,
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
                label: l10n.cuCuaCopyLocalSetup,
                icon: PolyglotIcons.copy,
                variant: SettingsButtonVariant.secondary,
                compact: true,
                onTap: () => unawaited(
                  _copyCommand(
                    'cua host setup --direct 127.0.0.1:3211 --share desktop',
                    l10n.cuCuaLocalSetupDesc,
                  ),
                ),
              ),
              SettingsButton(
                label: cu.isDiscoveringCuaTargets
                    ? l10n.commonSearching
                    : l10n.cuCuaFindTargets,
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
    final l10n = context.l10n;
    final status = detection?.status;
    final (String badgeLabel, SettingsTone badgeTone, String statusCopy) =
        switch (status) {
          ComputerUseBackendStatus.installed => (
            l10n.cuBadgeReady,
            SettingsTone.success,
            l10n.cuToolStatusReady,
          ),
          ComputerUseBackendStatus.runnableViaNpx => (
            l10n.cuToolBadgeOnDemand,
            SettingsTone.accent,
            l10n.cuToolStatusOnDemand,
          ),
          ComputerUseBackendStatus.unsupportedPlatform => (
            l10n.cuToolBadgeWrongOs,
            SettingsTone.neutral,
            l10n.cuToolStatusWrongOs,
          ),
          ComputerUseBackendStatus.notInstalled || null => (
            l10n.cuToolBadgeNotInstalled,
            SettingsTone.warning,
            l10n.cuToolStatusNotInstalled,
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
                    label: l10n.commonAskAgent,
                    icon: Icons.auto_awesome_rounded,
                    variant: SettingsButtonVariant.secondary,
                    compact: true,
                    tooltip: l10n.cuToolAskAgentTooltip(preset.name),
                    onTap: () => _askAgentToInstallBackend(preset),
                  ),
                SettingsButton(
                  key: ValueKey<String>(
                    'copy-install-${preset.id.wireValue}',
                  ),
                  label: l10n.cuToolCopyInstall,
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
    AppLocalizations l10n,
    ComputerUseCheckItem item,
  ) {
    final granted = item.status == ComputerUseCheckStatus.granted;
    return switch (item.id) {
      'win_uia' => (
        l10n.cuCheckWinUiaTitle,
        granted ? l10n.cuCheckWinUiaGranted : l10n.cuCheckWinUiaMissing,
        null,
      ),
      'win_dpi' => (
        l10n.cuCheckWinDpiTitle,
        l10n.cuCheckWinDpiDetail,
        null,
      ),
      'win_capture_input' => (
        l10n.cuCheckWinCaptureTitle,
        l10n.cuCheckWinCaptureDetail,
        null,
      ),
      'win_uiaccess' => (
        l10n.cuCheckWinUiAccessTitle,
        granted
            ? l10n.cuCheckWinUiAccessGranted
            : l10n.cuCheckWinUiAccessMissing,
        granted ? null : l10n.browserCopySetupCommand,
      ),
      'mac_sandbox' => (
        l10n.cuCheckMacSandboxTitle,
        l10n.cuCheckMacSandboxDetail,
        null,
      ),
      'mac_accessibility' => (
        item.staleAfterSignatureChange
            ? l10n.cuCheckMacAccTitleStale
            : l10n.cuCheckMacAccTitle,
        granted
            ? l10n.cuCheckMacAccGranted
            : (item.staleAfterSignatureChange
                  ? l10n.cuCheckMacAccStale
                  : l10n.cuCheckMacAccMissing),
        granted
            ? null
            : (item.staleAfterSignatureChange
                  ? l10n.cuActionResetReopen
                  : l10n.cuActionOpenAccessibility),
      ),
      'mac_screen' => (
        item.staleAfterSignatureChange
            ? l10n.cuCheckMacScreenTitleStale
            : l10n.cuCheckMacScreenTitle,
        granted
            ? l10n.cuCheckMacScreenGranted
            : (item.staleAfterSignatureChange
                  ? l10n.cuCheckMacScreenStale
                  : l10n.cuCheckMacScreenMissing),
        granted
            ? null
            : (item.staleAfterSignatureChange
                  ? l10n.cuActionResetReopen
                  : l10n.cuActionOpenScreenRecording),
      ),
      'mac_signing' => (
        l10n.cuCheckMacSigningTitle,
        granted
            ? l10n.cuCheckMacSigningGranted
            : l10n.cuCheckMacSigningMissing,
        granted ? null : l10n.cuActionCopySigningGuide,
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
    final l10n = context.l10n;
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
    final (title, detail, actionLabel) = _friendlyCheckCopy(l10n, item);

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
                label: l10n.commonAskAgent,
                icon: Icons.auto_awesome_rounded,
                variant: SettingsButtonVariant.secondary,
                compact: true,
                tooltip: l10n.cuCheckAskAgentTooltip,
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
                label: l10n.cuActionResetStale,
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
