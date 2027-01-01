import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../design/polyglot_theme.dart';
import 'settings_primitives.dart';

/// Modal dialog for creating a new external MCP connector definition on the
/// `polyglot-keyring` Host Control Plane (`PLG-9`).
final class ExternalMcpAddConnectorDialog extends StatefulWidget {
  const ExternalMcpAddConnectorDialog({super.key});

  @override
  State<ExternalMcpAddConnectorDialog> createState() =>
      _ExternalMcpAddConnectorDialogState();
}

final class _ExternalMcpAddConnectorDialogState
    extends State<ExternalMcpAddConnectorDialog> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _idController = TextEditingController();
  final TextEditingController _endpointController = TextEditingController();
  final TextEditingController _scopesController = TextEditingController();
  final TextEditingController _staticClientIdController =
      TextEditingController();
  final TextEditingController _headerNameController = TextEditingController();
  final TextEditingController _headerPrefixController = TextEditingController();

  bool _idEditedManually = false;
  KeyringAuthMode _authMode = KeyringAuthMode.oauth21;
  KeyringPermissionPolicy _policy = KeyringPermissionPolicy.standard;
  String? _validationError;

  @override
  void dispose() {
    _nameController.dispose();
    _idController.dispose();
    _endpointController.dispose();
    _scopesController.dispose();
    _staticClientIdController.dispose();
    _headerNameController.dispose();
    _headerPrefixController.dispose();
    super.dispose();
  }

  void _onNameChanged(String value) {
    if (_idEditedManually) return;
    final slug = value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    _idController.text = slug;
  }

  void _submit() {
    final name = _nameController.text.trim();
    final id = _idController.text.trim();
    final endpoint = _endpointController.text.trim();
    if (name.isEmpty) {
      setState(() => _validationError = 'Connector name is required.');
      return;
    }
    if (id.isEmpty || !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]*$').hasMatch(id)) {
      setState(
        () => _validationError =
            'Connector ID must start with an alphanumeric character and use only letters, digits, ".", "_", or "-".',
      );
      return;
    }
    final parsedUri = Uri.tryParse(endpoint);
    if (parsedUri == null ||
        (parsedUri.scheme != 'https' && parsedUri.scheme != 'http') ||
        parsedUri.host.isEmpty) {
      setState(
        () => _validationError =
            'Endpoint URL must be a valid https:// MCP endpoint.',
      );
      return;
    }

    final scopes = _scopesController.text
        .split(RegExp(r'[\s,]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);

    Navigator.of(context).pop(
      KeyringUpsertConnectorRequest(
        id: id,
        name: name,
        endpointUrl: endpoint,
        authMode: _authMode,
        policy: _policy,
        oauthScopes: _authMode == KeyringAuthMode.oauth21
            ? scopes
            : const <String>[],
        staticClientId: _authMode == KeyringAuthMode.oauth21
            ? _nullIfEmpty(_staticClientIdController.text)
            : null,
        apiKeyHeaderName: _authMode == KeyringAuthMode.apiKey
            ? _nullIfEmpty(_headerNameController.text)
            : null,
        apiKeyPrefix: _authMode == KeyringAuthMode.apiKey
            ? _nullIfEmpty(_headerPrefixController.text)
            : null,
      ),
    );
  }

  static String? _nullIfEmpty(String raw) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.borderStrong),
          ),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Add External MCP Connector',
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 14,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 14),
                SettingsTextField(
                  controller: _nameController,
                  label: 'Display Name',
                  hintText: 'e.g. Acme Issues',
                  onChanged: _onNameChanged,
                ),
                const SizedBox(height: 10),
                SettingsTextField(
                  controller: _idController,
                  label: 'Connector ID',
                  hintText: 'e.g. acme-issues',
                  mono: true,
                  onChanged: (_) => _idEditedManually = true,
                ),
                const SizedBox(height: 10),
                SettingsTextField(
                  controller: _endpointController,
                  label: 'Streamable HTTP Endpoint URL',
                  hintText: 'https://mcp.example.com/v1',
                  mono: true,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Auth Mode',
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 11,
                              weight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 5),
                          SettingsSegmentedControl<KeyringAuthMode>(
                            value: _authMode,
                            expand: true,
                            items: const <(KeyringAuthMode, String)>[
                              (KeyringAuthMode.oauth21, 'OAuth 2.1'),
                              (KeyringAuthMode.apiKey, 'API Key'),
                            ],
                            onChanged: (next) =>
                                setState(() => _authMode = next),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Policy',
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 11,
                              weight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 5),
                          SettingsSegmentedControl<KeyringPermissionPolicy>(
                            value: _policy,
                            expand: true,
                            items: const <(KeyringPermissionPolicy, String)>[
                              (KeyringPermissionPolicy.standard, 'Standard'),
                              (KeyringPermissionPolicy.readOnly, 'Read Only'),
                            ],
                            onChanged: (next) => setState(() => _policy = next),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (_authMode == KeyringAuthMode.oauth21) ...[
                  SettingsTextField(
                    controller: _scopesController,
                    label: 'OAuth Scopes (optional)',
                    hintText: 'Leave blank for server defaults (e.g. read write)',
                    mono: true,
                  ),
                  const SizedBox(height: 10),
                  SettingsTextField(
                    controller: _staticClientIdController,
                    label: 'Static Client ID (optional)',
                    hintText: 'Only needed if server lacks dynamic registration',
                    mono: true,
                  ),
                ] else ...[
                  SettingsTextField(
                    controller: _headerNameController,
                    label: 'Header Name (optional)',
                    hintText: 'Authorization',
                    mono: true,
                  ),
                  const SizedBox(height: 10),
                  SettingsTextField(
                    controller: _headerPrefixController,
                    label: 'Header Prefix (optional)',
                    hintText: 'Bearer ',
                    mono: true,
                  ),
                ],
                if (_validationError != null) ...[
                  const SizedBox(height: 10),
                  SettingsNoticeBanner(
                    message: _validationError!,
                    tone: SettingsTone.danger,
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    SettingsButton(
                      label: 'Cancel',
                      variant: SettingsButtonVariant.quiet,
                      onTap: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 8),
                    SettingsButton(
                      label: 'Save Connector',
                      variant: SettingsButtonVariant.primary,
                      onTap: _submit,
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
