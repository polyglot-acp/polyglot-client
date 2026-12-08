import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_adapter.dart';
import '../../../agents/agent_profile.dart';
import '../../../agents/agent_registry.dart';
import '../../../services/app_settings.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/provider_icon.dart';

/// Aerospace configuration modal for built-in Antigravity (`agy acp`),
/// supporting both default Google Account OAuth and isolated custom
/// `GEMINI_API_KEY` + `GOOGLE_GEMINI_BASE_URL` configuration.
final class AntigravityConfigDialog extends StatefulWidget {
  const AntigravityConfigDialog({
    super.key,
    required this.settingsService,
    required this.agentRegistry,
    this.workingDirectory,
  });

  final SettingsService settingsService;
  final AgentRegistry agentRegistry;
  final String? workingDirectory;

  static Future<bool?> show(
    BuildContext context, {
    required SettingsService settingsService,
    required AgentRegistry agentRegistry,
    String? workingDirectory,
  }) => showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss Antigravity configuration',
    barrierColor: Colors.black.withValues(alpha: 0.38),
    transitionDuration: PolyglotMotion.fast(context),
    pageBuilder: (_, _, _) => AntigravityConfigDialog(
      settingsService: settingsService,
      agentRegistry: agentRegistry,
      workingDirectory: workingDirectory,
    ),
    transitionBuilder: (_, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: PolyglotMotion.easeOut,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );

  @override
  State<AntigravityConfigDialog> createState() =>
      _AntigravityConfigDialogState();
}

final class _AntigravityConfigDialogState
    extends State<AntigravityConfigDialog> {
  late bool _useCustomApi;
  late final TextEditingController _apiKeyCtrl;
  late final TextEditingController _baseUrlCtrl;
  late final TextEditingController _execCtrl;
  bool _obscureKey = true;
  bool _testing = false;
  AgentHandshakeResult? _handshake;

  @override
  void initState() {
    super.initState();
    final s = widget.settingsService.settings;
    _useCustomApi = s.agyUseCustomApi;
    _apiKeyCtrl = TextEditingController(text: s.agyApiKey);
    _baseUrlCtrl = TextEditingController(text: s.agyBaseUrl);
    _execCtrl = TextEditingController(
      text: s.executableOverrideFor('agy') ?? '',
    );
  }

  @override
  void dispose() {
    _apiKeyCtrl.dispose();
    _baseUrlCtrl.dispose();
    _execCtrl.dispose();
    super.dispose();
  }

  String? get _validationError {
    if (!_useCustomApi) return null;
    final key = _apiKeyCtrl.text.trim();
    if (key.isEmpty) {
      return 'Enter a Gemini API key to use custom API mode.';
    }
    final rawUrl = _baseUrlCtrl.text.trim();
    if (rawUrl.isNotEmpty) {
      final uri = Uri.tryParse(rawUrl);
      if (uri == null ||
          !(uri.scheme == 'http' || uri.scheme == 'https') ||
          uri.host.isEmpty) {
        return 'Base URL must be a valid http:// or https:// URL.';
      }
    }
    return null;
  }

  AgentProfile _buildCandidateProfile() => AgentPresets.agy(
    useCustomApi: _useCustomApi,
    apiKey: _apiKeyCtrl.text.trim(),
    baseUrl: _baseUrlCtrl.text.trim(),
  );

  Future<void> _testConnection() async {
    if (_validationError != null) return;
    setState(() {
      _testing = true;
      _handshake = null;
    });
    final execOverride = _execCtrl.text.trim();
    final result = await widget.agentRegistry.testHandshake(
      _buildCandidateProfile(),
      workingDirectory: widget.workingDirectory,
      executableOverride: execOverride.isEmpty ? null : execOverride,
    );
    if (!mounted) return;
    setState(() {
      _testing = false;
      _handshake = result;
    });
  }

  Future<void> _save() async {
    if (_validationError != null) return;
    await widget.settingsService.setAgyApiConfig(
      useCustomApi: _useCustomApi,
      apiKey: _apiKeyCtrl.text.trim(),
      baseUrl: _baseUrlCtrl.text.trim(),
    );
    final exec = _execCtrl.text.trim();
    final prevExec =
        widget.settingsService.settings.executableOverrideFor('agy') ?? '';
    if (exec != prevExec) {
      await widget.settingsService.setAgentExecutablePath(
        'agy',
        exec.isEmpty ? null : exec,
      );
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final error = _validationError;
    final canSave = error == null && !_testing;

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 512),
        child: Container(
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.75),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(
                  alpha: context.isDark ? 0.45 : 0.14,
                ),
                offset: const Offset(0, 14),
                blurRadius: 32,
                spreadRadius: -4,
              ),
            ],
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: colors.bgSubtle,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Center(
                        child: ProviderIcon(
                          kind: AgentProviderKind.antigravity,
                          size: 16,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Configure Antigravity (agy)',
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 14,
                              weight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Authentication mode, custom Gemini API endpoint & CLI path',
                            style: PolyglotTypography.uiLabel(
                              colors.textMuted,
                              size: 11,
                              weight: FontWeight.w400,
                            ),
                          ),
                        ],
                      ),
                    ),
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => Navigator.of(context).pop(false),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            PolyglotIcons.close,
                            size: 15,
                            color: colors.textMuted,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  'Authentication & API Mode',
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 11,
                    weight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: colors.bgSubtle,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: colors.borderSubtle.withValues(alpha: 0.65),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: _ModeSegment(
                          key: const ValueKey<String>(
                            'agy-mode-google-account',
                          ),
                          label: 'Google Account',
                          selected: !_useCustomApi,
                          onTap: () => setState(() {
                            _useCustomApi = false;
                            _handshake = null;
                          }),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: _ModeSegment(
                          key: const ValueKey<String>('agy-mode-custom-api'),
                          label: 'Custom API Key & Endpoint',
                          selected: _useCustomApi,
                          onTap: () => setState(() {
                            _useCustomApi = true;
                            _handshake = null;
                          }),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_useCustomApi) ...[
                  const SizedBox(height: 14),
                  _ConfigInputField(
                    fieldKey: const ValueKey<String>('agy-api-key-input'),
                    label: 'Gemini API Key (GEMINI_API_KEY)',
                    hint: 'AIza... or custom gateway API key',
                    controller: _apiKeyCtrl,
                    mono: true,
                    obscureText: _obscureKey,
                    onChanged: (_) => setState(() => _handshake = null),
                    suffix: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => setState(() => _obscureKey = !_obscureKey),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Icon(
                            _obscureKey
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                            size: 15,
                            color: colors.textMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _ConfigInputField(
                    fieldKey: const ValueKey<String>('agy-base-url-input'),
                    label:
                        'Custom Endpoint URL (GOOGLE_GEMINI_BASE_URL, optional)',
                    hint: 'https://generativelanguage.googleapis.com',
                    controller: _baseUrlCtrl,
                    mono: true,
                    onChanged: (_) => setState(() => _handshake = null),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: colors.bgSubtle.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Polyglot launches agy acp with --app-data-dir ${AgentPresets.agyCustomApiAppDataDir} '
                      '(modelProvider: "gemini") so your terminal agy Google Account sign-in stays untouched.',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 10.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ),
                ] else ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: colors.bgSubtle.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Uses your local Antigravity CLI Google Account / Keyring session and subscription quota.',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                _ConfigInputField(
                  fieldKey: const ValueKey<String>('agy-exec-override-input'),
                  label: 'CLI executable override (optional)',
                  hint: 'agy (auto-detected from PATH)',
                  controller: _execCtrl,
                  mono: true,
                  onChanged: (_) => setState(() => _handshake = null),
                ),
                if (error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    error,
                    style: PolyglotTypography.uiLabel(
                      colors.statusDanger,
                      size: 11,
                      weight: FontWeight.w500,
                    ),
                  ),
                ],
                if (_handshake != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: _handshake!.success
                          ? colors.statusOkSubtle
                          : colors.statusDanger.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _handshake!.success
                              ? PolyglotIcons.check
                              : PolyglotIcons.alert,
                          size: 14,
                          color: _handshake!.success
                              ? colors.statusOk
                              : colors.statusDanger,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _handshake!.success
                                ? 'Connected to ${_handshake!.agentName ?? 'Antigravity'} '
                                      '(ACP v${_handshake!.protocolVersion})'
                                : (_handshake!.errorMessage ??
                                      'ACP handshake failed.'),
                            style: PolyglotTypography.uiLabel(
                              _handshake!.success
                                  ? colors.statusOk
                                  : colors.statusDanger,
                              size: 11.5,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                Row(
                  children: [
                    _QuietDialogButton(
                      label: _testing ? 'Testing…' : 'Test connection',
                      onTap: canSave ? () => unawaited(_testConnection()) : null,
                    ),
                    const Spacer(),
                    _QuietDialogButton(
                      label: 'Cancel',
                      onTap: () => Navigator.of(context).pop(false),
                    ),
                    const SizedBox(width: 8),
                    _PrimaryDialogButton(
                      key: const ValueKey<String>('agy-config-save-button'),
                      label: 'Save',
                      onTap: canSave ? () => unawaited(_save()) : null,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _ModeSegment extends StatelessWidget {
  const _ModeSegment({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 10),
          decoration: BoxDecoration(
            color: selected ? colors.bgElevated : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: selected
                  ? colors.borderSubtle.withValues(alpha: 0.75)
                  : Colors.transparent,
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.uiLabel(
              selected ? colors.textPrimary : colors.textMuted,
              size: 11.5,
              weight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

final class _ConfigInputField extends StatelessWidget {
  const _ConfigInputField({
    this.fieldKey,
    required this.label,
    required this.hint,
    required this.controller,
    this.mono = false,
    this.obscureText = false,
    this.onChanged,
    this.suffix,
  });

  final Key? fieldKey;
  final String label;
  final String hint;
  final TextEditingController controller;
  final bool mono;
  final bool obscureText;
  final ValueChanged<String>? onChanged;
  final Widget? suffix;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: PolyglotTypography.uiLabel(
            colors.textSecondary,
            size: 11,
            weight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 5),
        Container(
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.7),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  key: fieldKey,
                  controller: controller,
                  obscureText: obscureText,
                  onChanged: onChanged,
                  style: mono
                      ? PolyglotTypography.mono(colors.textPrimary, size: 12)
                      : PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 12.5,
                        ),
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                    hintText: hint,
                    hintStyle: mono
                        ? PolyglotTypography.mono(colors.textMuted, size: 12)
                        : PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 12,
                          ),
                  ),
                ),
              ),
              ?suffix,
            ],
          ),
        ),
      ],
    );
  }
}

final class _QuietDialogButton extends StatelessWidget {
  const _QuietDialogButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = onTap != null;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Text(
            label,
            style: PolyglotTypography.uiLabel(
              enabled ? colors.textSecondary : colors.textMuted,
              size: 12,
              weight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

final class _PrimaryDialogButton extends StatelessWidget {
  const _PrimaryDialogButton({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = onTap != null;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: enabled
                ? colors.accentPrimary
                : colors.accentPrimary.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Text(
            label,
            style: PolyglotTypography.uiLabel(
              colors.accentOnPrimary,
              size: 12,
              weight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}
