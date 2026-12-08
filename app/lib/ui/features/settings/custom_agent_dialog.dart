import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_adapter.dart';
import '../../../agents/agent_profile.dart';
import '../../../agents/agent_registry.dart';
import '../../../l10n/l10n.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';

/// Calm tonal modal (`03D` spec) for adding or editing any custom stdio
/// JSON-RPC 2.0 ACP server profile, with live handshake verification.
final class CustomAgentDialog extends StatefulWidget {
  const CustomAgentDialog({
    super.key,
    required this.agentRegistry,
    this.existing,
    this.workingDirectory,
  });

  final AgentRegistry agentRegistry;
  final AgentProfile? existing;
  final String? workingDirectory;

  static Future<AgentProfile?> show(
    BuildContext context, {
    required AgentRegistry agentRegistry,
    AgentProfile? existing,
    String? workingDirectory,
  }) => showGeneralDialog<AgentProfile>(
    context: context,
    barrierDismissible: true,
    barrierLabel: context.l10n.commonClose,
    barrierColor: Colors.black.withValues(alpha: 0.38),
    transitionDuration: PolyglotMotion.fast(context),
    pageBuilder: (_, _, _) => CustomAgentDialog(
      agentRegistry: agentRegistry,
      existing: existing,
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
  State<CustomAgentDialog> createState() => _CustomAgentDialogState();
}

final class _CustomAgentDialogState extends State<CustomAgentDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _cmdCtrl;
  late final TextEditingController _argsCtrl;
  late final TextEditingController _envCtrl;
  bool _testing = false;
  AgentHandshakeResult? _handshake;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameCtrl = TextEditingController(text: e?.name ?? '');
    _cmdCtrl = TextEditingController(text: e?.command ?? '');
    _argsCtrl = TextEditingController(text: e?.args.join(' ') ?? '');
    _envCtrl = TextEditingController(
      text: e != null
          ? e.env.entries.map((kv) => '${kv.key}=${kv.value}').join('\n')
          : '',
    );
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _cmdCtrl.dispose();
    _argsCtrl.dispose();
    _envCtrl.dispose();
    super.dispose();
  }

  AgentProfile? _buildCandidateProfile() {
    final name = _nameCtrl.text.trim();
    final command = _cmdCtrl.text.trim();
    if (name.isEmpty || command.isEmpty) return null;

    final slug = name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    final id =
        widget.existing?.id ??
        'custom-${slug.isEmpty ? DateTime.now().millisecondsSinceEpoch : slug}';

    final args = _argsCtrl.text
        .trim()
        .split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty)
        .toList(growable: false);

    final env = <String, String>{};
    for (final line in _envCtrl.text.split(RegExp(r'[\r\n,]+'))) {
      final idx = line.indexOf('=');
      if (idx > 0) {
        final k = line.substring(0, idx).trim();
        final v = line.substring(idx + 1).trim();
        if (k.isNotEmpty) env[k] = v;
      }
    }

    return AgentProfile(
      id: id,
      name: name,
      command: command,
      args: args,
      env: Map<String, String>.unmodifiable(env),
      isBuiltIn: false,
      providerKind: AgentProviderKind.custom,
    );
  }

  Future<void> _testHandshake() async {
    final candidate = _buildCandidateProfile();
    if (candidate == null) return;
    setState(() {
      _testing = true;
      _handshake = null;
    });
    final result = await widget.agentRegistry.testHandshake(
      candidate,
      workingDirectory: widget.workingDirectory,
    );
    if (!mounted) return;
    setState(() {
      _testing = false;
      _handshake = result;
    });
  }

  Future<void> _save() async {
    final candidate = _buildCandidateProfile();
    if (candidate == null) return;
    await widget.agentRegistry.upsertCustomProfile(
      candidate,
      discoveredCapabilities: _handshake?.capabilityProfile,
    );
    if (!mounted) return;
    Navigator.of(context).pop(candidate);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final canSubmit =
        _nameCtrl.text.trim().isNotEmpty && _cmdCtrl.text.trim().isNotEmpty;

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 494),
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
                      child: Center(
                        child: Icon(
                          PolyglotIcons.terminal,
                          size: 16,
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.existing == null
                                ? l10n.customAgentAddTitle
                                : l10n.customAgentConfigureTitle(
                                    widget.existing!.name,
                                  ),
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 14,
                              weight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            l10n.customAgentSubtitle,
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
                        onTap: () => Navigator.of(context).pop(),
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
                _TonalInputField(
                  label: l10n.projectFolderDisplayNameLabel,
                  hint: l10n.customAgentNameHint,
                  controller: _nameCtrl,
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 120,
                      child: _TonalInputField(
                        label: l10n.customAgentExecutableLabel,
                        hint: 'npx',
                        controller: _cmdCtrl,
                        mono: true,
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _TonalInputField(
                        label: l10n.customAgentArgumentsLabel,
                        hint: '-y @zed-industries/claude-code-acp',
                        controller: _argsCtrl,
                        mono: true,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _TonalInputField(
                  label: l10n.customAgentEnvLabel,
                  hint: l10n.customAgentEnvHint,
                  controller: _envCtrl,
                  mono: true,
                ),
                if (_handshake != null) ...[
                  const SizedBox(height: 13),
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
                                ? '${l10n.customAgentHandshakeOk('${_handshake!.protocolVersion}')}'
                                      '${_handshake!.loadSession ? ' · loadSession' : ''}'
                                      '${_handshake!.configOptionCount > 0 ? l10n.customAgentHandshakeConfigOptions(_handshake!.configOptionCount) : ''}'
                                : (_handshake!.errorMessage ??
                                      l10n.customAgentHandshakeFailed),
                            style: PolyglotTypography.mono(
                              _handshake!.success
                                  ? colors.statusOk
                                  : colors.statusDanger,
                              size: 10.5,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    MouseRegion(
                      cursor: (canSubmit && !_testing)
                          ? SystemMouseCursors.click
                          : SystemMouseCursors.basic,
                      child: GestureDetector(
                        onTap: (canSubmit && !_testing) ? _testHandshake : null,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: colors.bgSubtle,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            _testing
                                ? l10n.commonTesting
                                : l10n.customAgentTestHandshake,
                            style: PolyglotTypography.uiLabel(
                              canSubmit ? colors.textPrimary : colors.textMuted,
                              size: 11.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => Navigator.of(context).pop(),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 8,
                          ),
                          child: Text(
                            l10n.commonCancel,
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 11.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    MouseRegion(
                      cursor: canSubmit
                          ? SystemMouseCursors.click
                          : SystemMouseCursors.basic,
                      child: GestureDetector(
                        onTap: canSubmit ? _save : null,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: canSubmit
                                ? colors.accentPrimary
                                : colors.bgHover,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            l10n.customAgentSave,
                            style: PolyglotTypography.uiLabel(
                              canSubmit
                                  ? colors.accentOnPrimary
                                  : colors.textMuted,
                              size: 11.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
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

final class _TonalInputField extends StatelessWidget {
  const _TonalInputField({
    required this.label,
    required this.hint,
    required this.controller,
    this.mono = false,
    this.onChanged,
  });

  final String label;
  final String hint;
  final TextEditingController controller;
  final bool mono;
  final ValueChanged<String>? onChanged;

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
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            color: colors.bgSubtle,
            borderRadius: BorderRadius.circular(8),
          ),
          child: TextField(
            controller: controller,
            onChanged: onChanged,
            style: mono
                ? PolyglotTypography.mono(colors.textPrimary, size: 11.5)
                : PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12,
                    weight: FontWeight.w400,
                  ),
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              contentPadding: EdgeInsets.zero,
              hintText: hint,
              hintStyle: mono
                  ? PolyglotTypography.mono(colors.textMuted, size: 11.5)
                  : PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 12,
                      weight: FontWeight.w400,
                    ),
            ),
          ),
        ),
      ],
    );
  }
}
