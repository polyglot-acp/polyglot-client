import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../design/polyglot_theme.dart';
import 'settings_primitives.dart';

/// Dedicated obscured modal dialog for submitting a static API key directly to
/// the `polyglot-keyring` Host Control Plane (`PLG-9`).
///
/// Clears its [TextEditingController] immediately upon submission, dismissal,
/// and widget disposal so plaintext keys are never retained in UI memory.
final class ExternalMcpSetApiKeyDialog extends StatefulWidget {
  const ExternalMcpSetApiKeyDialog({
    super.key,
    required this.connectorName,
    required this.onSubmit,
  });

  final String connectorName;
  final Future<KeyringConnectorSummary> Function(String apiKey) onSubmit;

  @override
  State<ExternalMcpSetApiKeyDialog> createState() =>
      _ExternalMcpSetApiKeyDialogState();
}

final class _ExternalMcpSetApiKeyDialogState
    extends State<ExternalMcpSetApiKeyDialog> {
  final TextEditingController _apiKeyController = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _apiKeyController.clear();
    _apiKeyController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final key = _apiKeyController.text.trim();
    if (key.isEmpty) {
      setState(() => _error = 'API key must not be empty.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSubmit(key);
      _apiKeyController.clear();
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is KeyringGatewayException
            ? '${error.code}: ${error.message}'
            : error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.borderStrong),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Set API Key · ${widget.connectorName}',
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 14,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Submitted directly to the local keyring Control Plane and encrypted under your OS root key. Never stored in settings.json.',
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11.5,
                  weight: FontWeight.w400,
                ).copyWith(height: 1.4),
              ),
              const SizedBox(height: 12),
              SettingsTextField(
                controller: _apiKeyController,
                label: 'API Key',
                hintText: 'Paste API key or personal access token',
                mono: true,
                obscureText: true,
                onSubmitted: (_) => unawaited(_save()),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                SettingsNoticeBanner(
                  message: _error!,
                  tone: SettingsTone.danger,
                ),
              ],
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  SettingsButton(
                    label: 'Cancel',
                    variant: SettingsButtonVariant.quiet,
                    onTap: _saving
                        ? null
                        : () {
                            _apiKeyController.clear();
                            Navigator.of(context).pop(false);
                          },
                  ),
                  const SizedBox(width: 8),
                  SettingsButton(
                    label: 'Save Key',
                    variant: SettingsButtonVariant.primary,
                    loading: _saving,
                    onTap: _saving ? null : () => unawaited(_save()),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Confirmation dialog shown before revoking and deleting an external MCP
/// connector (`PLG-9`).
final class ExternalMcpDeleteConnectorDialog extends StatelessWidget {
  const ExternalMcpDeleteConnectorDialog({
    super.key,
    required this.connectorName,
    required this.connectorId,
  });

  final String connectorName;
  final String connectorId;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.borderStrong),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Delete "$connectorName"?',
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 14,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Polyglot will attempt RFC 7009 remote token revocation, destroy local encrypted credentials, and remove connector "$connectorId" and its cached tool catalog.',
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11.5,
                  weight: FontWeight.w400,
                ).copyWith(height: 1.42),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  SettingsButton(
                    label: 'Cancel',
                    variant: SettingsButtonVariant.quiet,
                    onTap: () => Navigator.of(context).pop(false),
                  ),
                  const SizedBox(width: 8),
                  SettingsButton(
                    label: 'Delete Connector',
                    variant: SettingsButtonVariant.danger,
                    onTap: () => Navigator.of(context).pop(true),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
