import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../../infra/keyring/keyring_sidecar_service.dart';
import '../../../services/external_mcp_service.dart';
import '../../design/polyglot_theme.dart';
import 'external_mcp_dialogs.dart';
import 'settings_primitives.dart';

/// Default interval between Control Plane `connector.oauth_status` checks while
/// an interactive browser OAuth flow is in flight (`PLG-9`, bounded by
/// [kDefaultOAuthStatusPollTimeout] and cancelled immediately on completion or
/// user cancel).
const Duration kDefaultOAuthStatusPollInterval = Duration(seconds: 2);

/// Default ceiling for active browser OAuth polling (aligned with
/// `KeyringConfig::oauth_callback_timeout` in `polyglot-keyring`).
const Duration kDefaultOAuthStatusPollTimeout = Duration(minutes: 5);

/// Lightweight "one-and-a-half page" Settings tab for managing local
/// `polyglot-keyring` external MCP connectors (`PLG-9`).
///
/// Security invariants:
/// - Communicates strictly through [ExternalMcpManagerPort] (Control Plane).
/// - Never writes API keys or OAuth tokens into `AppSettings` or logs.
/// - Clears API key text controllers immediately after submission/dismissal.
final class ExternalMcpSettingsTab extends StatefulWidget {
  const ExternalMcpSettingsTab({
    super.key,
    required this.externalMcpService,
    this.oauthPollInterval = kDefaultOAuthStatusPollInterval,
    this.oauthPollTimeout = kDefaultOAuthStatusPollTimeout,
  });

  final ExternalMcpManagerPort externalMcpService;
  final Duration oauthPollInterval;
  final Duration oauthPollTimeout;

  @override
  State<ExternalMcpSettingsTab> createState() => _ExternalMcpSettingsTabState();
}

final class _ExternalMcpSettingsTabState extends State<ExternalMcpSettingsTab> {
  String? _busyConnectorId;
  String? _notice;
  SettingsTone _noticeTone = SettingsTone.accent;

  // Active browser OAuth transaction state (chained one-shot Timer so polls
  // never overlap and stop immediately on terminal status/cancel/dispose).
  String? _oauthState;
  String? _oauthConnectorId;
  String? _oauthConnectorName;
  Timer? _oauthNextCheckTimer;
  DateTime? _oauthDeadline;

  @override
  void initState() {
    super.initState();
    widget.externalMcpService.addListener(_onServiceChanged);
    if (widget.externalMcpService.sidecarStatus == KeyringSidecarStatus.ready &&
        widget.externalMcpService.vaultStatus == null &&
        !widget.externalMcpService.isLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(widget.externalMcpService.refresh());
      });
    }
  }

  @override
  void didUpdateWidget(covariant ExternalMcpSettingsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.externalMcpService != widget.externalMcpService) {
      oldWidget.externalMcpService.removeListener(_onServiceChanged);
      widget.externalMcpService.addListener(_onServiceChanged);
    }
  }

  @override
  void dispose() {
    _cancelOAuthPolling(silent: true);
    widget.externalMcpService.removeListener(_onServiceChanged);
    super.dispose();
  }

  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  void _setNotice(String message, SettingsTone tone) {
    if (!mounted) return;
    setState(() {
      _notice = message;
      _noticeTone = tone;
    });
  }

  Future<void> _refresh() async {
    await widget.externalMcpService.refresh();
    final err = widget.externalMcpService.lastError;
    if (err != null && mounted) {
      _setNotice(err, SettingsTone.danger);
    }
  }

  Future<void> _openAddConnectorDialog() async {
    final request = await showDialog<KeyringUpsertConnectorRequest>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.36),
      builder: (_) => const ExternalMcpAddConnectorDialog(),
    );
    if (request == null || !mounted) return;

    setState(() => _busyConnectorId = request.id);
    try {
      final result = await widget.externalMcpService.upsertConnector(request);
      if (!mounted) return;
      final invalidated = result.credentialsInvalidated
          ? ' Prior credentials were cleared because the endpoint changed.'
          : '';
      _setNotice(
        'Saved connector "${result.connector.config.name}".$invalidated',
        SettingsTone.success,
      );
    } catch (error) {
      _setNotice(_formatError(error), SettingsTone.danger);
    } finally {
      if (mounted) setState(() => _busyConnectorId = null);
    }
  }

  Future<void> _setPolicy(
    KeyringConnectorSummary summary,
    KeyringPermissionPolicy policy,
  ) async {
    if (summary.config.policy == policy) return;
    setState(() => _busyConnectorId = summary.config.id);
    try {
      await widget.externalMcpService.setPolicy(
        connectorId: summary.config.id,
        policy: policy,
      );
      if (!mounted) return;
      final label = policy == KeyringPermissionPolicy.readOnly
          ? 'Read Only'
          : 'Standard';
      _setNotice(
        'Updated "${summary.config.name}" policy to $label.',
        SettingsTone.success,
      );
    } catch (error) {
      _setNotice(_formatError(error), SettingsTone.danger);
    } finally {
      if (mounted) setState(() => _busyConnectorId = null);
    }
  }

  Future<void> _openSetApiKeyDialog(KeyringConnectorSummary summary) async {
    final submitted = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.36),
      builder: (_) => ExternalMcpSetApiKeyDialog(
        connectorName: summary.config.name,
        onSubmit: (key) => widget.externalMcpService.setApiKey(
          connectorId: summary.config.id,
          apiKey: key,
        ),
      ),
    );
    if (submitted == true && mounted) {
      _setNotice(
        'Encrypted API key stored for "${summary.config.name}".',
        SettingsTone.success,
      );
    }
  }

  Future<void> _startOAuth(KeyringConnectorSummary summary) async {
    _cancelOAuthPolling(silent: true);
    setState(() => _busyConnectorId = summary.config.id);
    try {
      final started = await widget.externalMcpService.startOAuth(
        summary.config.id,
      );
      if (!mounted) return;
      final opened = await widget.externalMcpService.openAuthorizationUrl(
        started.authorizeUrl,
      );
      if (!mounted) return;
      setState(() {
        _oauthState = started.state;
        _oauthConnectorId = summary.config.id;
        _oauthConnectorName = summary.config.name;
        _oauthDeadline = DateTime.now().add(widget.oauthPollTimeout);
        _noticeTone = opened ? SettingsTone.accent : SettingsTone.warning;
        _notice = opened
            ? 'Browser opened for "${summary.config.name}". Complete sign-in to finish authorization.'
            : 'Could not launch browser automatically. Complete sign-in at ${started.authorizeUrl}';
      });
      _scheduleNextOAuthCheck(started.state);
    } catch (error) {
      _setNotice(_formatError(error), SettingsTone.danger);
    } finally {
      if (mounted) setState(() => _busyConnectorId = null);
    }
  }

  void _scheduleNextOAuthCheck(String expectedState) {
    _oauthNextCheckTimer?.cancel();
    if (!mounted || _oauthState != expectedState) return;
    _oauthNextCheckTimer = Timer(
      widget.oauthPollInterval,
      () => unawaited(_pollOAuthStatus(expectedState)),
    );
  }

  Future<void> _pollOAuthStatus(String expectedState) async {
    final connectorId = _oauthConnectorId;
    final connectorName = _oauthConnectorName;
    if (!mounted || _oauthState != expectedState || connectorId == null) {
      return;
    }
    if (_oauthDeadline != null && DateTime.now().isAfter(_oauthDeadline!)) {
      _cancelOAuthPolling(silent: true);
      _setNotice(
        'OAuth authorization for "${connectorName ?? connectorId}" timed out.',
        SettingsTone.warning,
      );
      return;
    }

    try {
      final statusRes = await widget.externalMcpService.oauthStatus(
        expectedState,
      );
      if (!mounted || _oauthState != expectedState) return;
      switch (statusRes.status) {
        case KeyringOAuthFlowStatus.pending:
          _scheduleNextOAuthCheck(expectedState);
        case KeyringOAuthFlowStatus.completed:
          _cancelOAuthPolling(silent: true);
          try {
            final synced = await widget.externalMcpService.syncCatalog(
              connectorId,
            );
            if (!mounted) return;
            _setNotice(
              'Authorized "${connectorName ?? connectorId}" and synced ${synced.toolCount} tools.',
              SettingsTone.success,
            );
          } catch (syncErr) {
            await widget.externalMcpService.refresh();
            if (!mounted) return;
            _setNotice(
              'Authorized "${connectorName ?? connectorId}", but tool sync failed: ${_formatError(syncErr)}',
              SettingsTone.warning,
            );
          }
        case KeyringOAuthFlowStatus.failed:
          _cancelOAuthPolling(silent: true);
          final detail = statusRes.error?.message ?? 'authorization failed';
          _setNotice(
            'OAuth failed for "${connectorName ?? connectorId}": $detail',
            SettingsTone.danger,
          );
      }
    } catch (error) {
      if (!mounted || _oauthState != expectedState) return;
      _cancelOAuthPolling(silent: true);
      _setNotice(_formatError(error), SettingsTone.danger);
    }
  }

  void _cancelOAuthPolling({bool silent = false}) {
    _oauthNextCheckTimer?.cancel();
    _oauthNextCheckTimer = null;
    _oauthState = null;
    _oauthConnectorId = null;
    _oauthConnectorName = null;
    _oauthDeadline = null;
    if (!silent && mounted) {
      _setNotice('OAuth authorization polling cancelled.', SettingsTone.neutral);
    }
  }

  Future<void> _syncCatalog(KeyringConnectorSummary summary) async {
    setState(() => _busyConnectorId = summary.config.id);
    try {
      final synced = await widget.externalMcpService.syncCatalog(
        summary.config.id,
      );
      if (!mounted) return;
      _setNotice(
        'Synced ${synced.toolCount} tools for "${summary.config.name}".',
        SettingsTone.success,
      );
    } catch (error) {
      _setNotice(_formatError(error), SettingsTone.danger);
    } finally {
      if (mounted) setState(() => _busyConnectorId = null);
    }
  }

  Future<void> _revokeConnector(KeyringConnectorSummary summary) async {
    setState(() => _busyConnectorId = summary.config.id);
    try {
      final outcome = await widget.externalMcpService.revokeConnector(
        summary.config.id,
      );
      if (!mounted) return;
      final localPart = outcome.localCleared
          ? 'Local credentials cleared'
          : 'Local credentials unchanged';
      final remotePart = outcome.remoteRevoked
          ? 'Remote RFC 7009 revoked'
          : 'Remote not revoked${outcome.remoteNote != null ? ' (${outcome.remoteNote})' : ''}';
      _setNotice(
        '"${summary.config.name}": $localPart · $remotePart.',
        outcome.remoteRevoked ? SettingsTone.success : SettingsTone.warning,
      );
    } catch (error) {
      _setNotice(_formatError(error), SettingsTone.danger);
    } finally {
      if (mounted) setState(() => _busyConnectorId = null);
    }
  }

  Future<void> _confirmAndDelete(KeyringConnectorSummary summary) async {
    final confirmed = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.36),
      builder: (_) => ExternalMcpDeleteConnectorDialog(
        connectorName: summary.config.name,
        connectorId: summary.config.id,
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busyConnectorId = summary.config.id);
    try {
      final result = await widget.externalMcpService.deleteConnector(
        summary.config.id,
      );
      if (!mounted) return;
      final remoteNote = result.remoteRevoked
          ? 'Remote credentials revoked.'
          : (result.remoteNote != null
                ? 'Remote note: ${result.remoteNote}'
                : 'Local connector removed.');
      _setNotice(
        'Deleted "${summary.config.name}". $remoteNote',
        SettingsTone.success,
      );
    } catch (error) {
      _setNotice(_formatError(error), SettingsTone.danger);
    } finally {
      if (mounted) setState(() => _busyConnectorId = null);
    }
  }

  static String _formatError(Object error) {
    if (error is KeyringGatewayException) {
      return '${error.code}: ${error.message}';
    }
    return error.toString();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final svc = widget.externalMcpService;
    final ready = svc.sidecarStatus == KeyringSidecarStatus.ready;
    final vault = svc.vaultStatus;
    final connectors = svc.connectors;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SettingsSectionCard(
          eyebrow: 'KEYRING GATEWAY',
          title: 'Local Credential Vault',
          description:
              'External MCP tokens and API keys stay encrypted inside the OS keyring sidecar and are never stored in Polyglot settings or exposed to agents.',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SettingsButton(
                label: 'Refresh',
                icon: Icons.refresh_rounded,
                compact: true,
                loading: svc.isLoading,
                onTap: _refresh,
              ),
              const SizedBox(width: 8),
              SettingsButton(
                label: 'Add Connector',
                icon: Icons.add_rounded,
                variant: SettingsButtonVariant.primary,
                compact: true,
                onTap: ready ? _openAddConnectorDialog : null,
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (ready && vault != null)
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SettingsStatusBadge(
                      label: vault.securityLevel.wireValue,
                      tone: SettingsTone.success,
                      showDot: true,
                    ),
                    SettingsStatusBadge(
                      label: vault.backendId,
                      tone: SettingsTone.neutral,
                      icon: Icons.shield_outlined,
                    ),
                    SettingsStatusBadge(
                      label:
                          '${vault.connectorCount} ${vault.connectorCount == 1 ? 'connector' : 'connectors'}',
                      tone: SettingsTone.accent,
                    ),
                  ],
                )
              else if (svc.sidecarStatus == KeyringSidecarStatus.starting)
                const SettingsNoticeBanner(
                  message: 'Starting local polyglot-keyring daemon…',
                  tone: SettingsTone.accent,
                )
              else
                SettingsNoticeBanner(
                  message:
                      svc.sidecarStatusMessage ??
                      'Local polyglot-keyring daemon is unavailable. Install polyglot-keyring on PATH or set POLYGLOT_KEYRING_BIN, then click Refresh.',
                  tone: svc.sidecarStatus == KeyringSidecarStatus.error
                      ? SettingsTone.danger
                      : SettingsTone.warning,
                ),
              if (_oauthState != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: colors.bgAccentSubtle,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: colors.accentPrimary.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.8,
                          color: colors.accentPrimary,
                        ),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          'Waiting for OAuth callback for "${_oauthConnectorName ?? _oauthConnectorId}"…',
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 11.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SettingsButton(
                        label: 'Cancel',
                        variant: SettingsButtonVariant.quiet,
                        compact: true,
                        onTap: _cancelOAuthPolling,
                      ),
                    ],
                  ),
                ),
              ],
              if (_notice != null) ...[
                const SizedBox(height: 10),
                SettingsNoticeBanner(
                  message: _notice!,
                  tone: _noticeTone,
                  onDismiss: () => setState(() => _notice = null),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        SettingsSectionCard(
          eyebrow: 'CONNECTORS',
          title: 'Configured External MCP Servers',
          description:
              'Tools are discovered on demand via polyglot_external_mcp_search. Read Only locks out all non-read-only tools even when session bypass is enabled.',
          child: connectors.isEmpty
              ? Row(
                  children: [
                    Expanded(
                      child: Text(
                        ready
                            ? 'No external MCP connectors configured yet.'
                            : 'Connect the local keyring daemon to list or add external MCP servers.',
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 12,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ),
                    if (ready) ...[
                      const SizedBox(width: 12),
                      SettingsButton(
                        label: 'Add Connector',
                        icon: Icons.add_rounded,
                        compact: true,
                        onTap: _openAddConnectorDialog,
                      ),
                    ],
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < connectors.length; i++) ...[
                      if (i > 0) const SettingsCardDivider(verticalMargin: 12),
                      _ConnectorRow(
                        summary: connectors[i],
                        busy: _busyConnectorId == connectors[i].config.id,
                        oauthPending:
                            _oauthConnectorId == connectors[i].config.id,
                        onPolicyChanged: (policy) =>
                            unawaited(_setPolicy(connectors[i], policy)),
                        onAuthorize: () => unawaited(_startOAuth(connectors[i])),
                        onSetApiKey: () =>
                            unawaited(_openSetApiKeyDialog(connectors[i])),
                        onSync: () => unawaited(_syncCatalog(connectors[i])),
                        onRevoke: () =>
                            unawaited(_revokeConnector(connectors[i])),
                        onDelete: () =>
                            unawaited(_confirmAndDelete(connectors[i])),
                      ),
                    ],
                  ],
                ),
        ),
      ],
    );
  }
}

final class _ConnectorRow extends StatelessWidget {
  const _ConnectorRow({
    required this.summary,
    required this.busy,
    required this.oauthPending,
    required this.onPolicyChanged,
    required this.onAuthorize,
    required this.onSetApiKey,
    required this.onSync,
    required this.onRevoke,
    required this.onDelete,
  });

  final KeyringConnectorSummary summary;
  final bool busy;
  final bool oauthPending;
  final ValueChanged<KeyringPermissionPolicy> onPolicyChanged;
  final VoidCallback onAuthorize;
  final VoidCallback onSetApiKey;
  final VoidCallback onSync;
  final VoidCallback onRevoke;
  final VoidCallback onDelete;

  static (String label, SettingsTone tone) _authStatusMeta(
    KeyringAuthStatus status,
  ) => switch (status) {
    KeyringAuthStatus.authorized => ('Authorized', SettingsTone.success),
    KeyringAuthStatus.refreshable => ('Refreshable', SettingsTone.accent),
    KeyringAuthStatus.needsReauth => ('Needs Reauth', SettingsTone.warning),
    KeyringAuthStatus.unauthenticated => (
      'Unauthenticated',
      SettingsTone.neutral,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final cfg = summary.config;
    final (statusLabel, statusTone) = _authStatusMeta(summary.authStatus);
    final authModeLabel = cfg.authMode == KeyringAuthMode.oauth21
        ? 'OAuth 2.1'
        : 'API Key';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Wrap(
                spacing: 7,
                runSpacing: 5,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    cfg.name,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 13,
                      weight: FontWeight.w600,
                    ),
                  ),
                  SettingsStatusBadge(label: cfg.id),
                  SettingsStatusBadge(
                    label: statusLabel,
                    tone: statusTone,
                    showDot: true,
                  ),
                  SettingsStatusBadge(label: authModeLabel),
                  SettingsStatusBadge(
                    label:
                        '${summary.cachedToolCount} ${summary.cachedToolCount == 1 ? 'tool' : 'tools'}',
                    tone: SettingsTone.neutral,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            SettingsSegmentedControl<KeyringPermissionPolicy>(
              value: cfg.policy,
              items: const <(KeyringPermissionPolicy, String)>[
                (KeyringPermissionPolicy.standard, 'Standard'),
                (KeyringPermissionPolicy.readOnly, 'Read Only'),
              ],
              onChanged: busy ? (_) {} : onPolicyChanged,
            ),
          ],
        ),
        const SizedBox(height: 5),
        Tooltip(
          message: cfg.endpointUrl,
          child: Text(
            cfg.endpointUrl,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.mono(colors.textMuted, size: 11),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 7,
          runSpacing: 6,
          children: [
            if (cfg.authMode == KeyringAuthMode.oauth21)
              SettingsButton(
                label: oauthPending ? 'Authorizing…' : 'Authorize',
                icon: Icons.open_in_browser_rounded,
                variant: summary.authStatus == KeyringAuthStatus.authorized
                    ? SettingsButtonVariant.secondary
                    : SettingsButtonVariant.primary,
                compact: true,
                loading: oauthPending,
                onTap: busy || oauthPending ? null : onAuthorize,
              )
            else
              SettingsButton(
                label: 'Set API Key',
                icon: Icons.key_rounded,
                variant: summary.authStatus == KeyringAuthStatus.authorized
                    ? SettingsButtonVariant.secondary
                    : SettingsButtonVariant.primary,
                compact: true,
                onTap: busy ? null : onSetApiKey,
              ),
            SettingsButton(
              label: 'Sync Tools',
              icon: Icons.sync_rounded,
              compact: true,
              loading: busy,
              onTap: busy ? null : onSync,
            ),
            SettingsButton(
              label: 'Revoke',
              icon: Icons.link_off_rounded,
              variant: SettingsButtonVariant.quiet,
              compact: true,
              onTap: busy ? null : onRevoke,
            ),
            SettingsButton(
              label: 'Delete',
              icon: Icons.delete_outline_rounded,
              variant: SettingsButtonVariant.danger,
              compact: true,
              onTap: busy ? null : onDelete,
            ),
          ],
        ),
      ],
    );
  }
}
