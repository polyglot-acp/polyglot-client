import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/hub_protocol.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/hub_relay_service.dart';
import '../../design/polyglot_theme.dart';
import 'settings_primitives.dart';

/// Settings tab for pairing with a self-hosted `polyglot-server` Relay Hub
/// (M6.1 C2C), sharing this desktop as a Node, and inspecting/controlling
/// live remote peer sessions.
final class RelaySettingsTab extends StatefulWidget {
  const RelaySettingsTab({
    super.key,
    required this.settingsService,
    required this.hubRelayService,
    this.onOpenRemoteSession,
    this.onCreateRemoteSession,
  });

  final SettingsService settingsService;
  final HubRelayService hubRelayService;
  final void Function(String nodeId, String sessionId)? onOpenRemoteSession;
  final Future<void> Function(
    String nodeId, {
    String? projectId,
    String? workspacePath,
  })?
  onCreateRemoteSession;

  @override
  State<RelaySettingsTab> createState() => _RelaySettingsTabState();
}

final class _RelaySettingsTabState extends State<RelaySettingsTab> {
  late final TextEditingController _serverUrlController;
  late final TextEditingController _pairingCodeController;
  late final TextEditingController _deviceNameController;
  late final TextEditingController _remotePromptController;
  late Listenable _mergedListenable;

  bool _busy = false;
  String? _notice;
  SettingsTone _noticeTone = SettingsTone.accent;
  HubPairingCodeResponse? _mintedCode;
  ({String nodeId, String sessionId})? _inspectedSession;

  @override
  void initState() {
    super.initState();
    final settings = widget.settingsService.settings;
    _serverUrlController = TextEditingController(
      text: settings.hubRelayUrl.isNotEmpty
          ? settings.hubRelayUrl
          : 'http://127.0.0.1:8787',
    );
    _pairingCodeController = TextEditingController();
    _deviceNameController = TextEditingController(
      text: settings.hubRelayDeviceName,
    );
    _remotePromptController = TextEditingController();
    _rebuildMergedListenable();
  }

  void _rebuildMergedListenable() {
    _mergedListenable = Listenable.merge([
      widget.settingsService,
      widget.hubRelayService,
    ]);
  }

  @override
  void didUpdateWidget(covariant RelaySettingsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settingsService != widget.settingsService ||
        oldWidget.hubRelayService != widget.hubRelayService) {
      _rebuildMergedListenable();
    }
  }

  @override
  void dispose() {
    _serverUrlController.dispose();
    _pairingCodeController.dispose();
    _deviceNameController.dispose();
    _remotePromptController.dispose();
    super.dispose();
  }

  Future<void> _testHealth() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final health = await widget.hubRelayService.testConnection(
        _serverUrlController.text,
      );
      if (!mounted) return;
      final l10n = context.l10n;
      setState(() {
        _noticeTone = SettingsTone.success;
        _notice = l10n.relayHealthOk(
          health.version.isNotEmpty ? health.version : 'ok',
          health.protocolVersion,
          health.onlineNodes,
        );
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = err.toString();
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pairAndConnect() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final paired = await widget.hubRelayService.pairWithCode(
        serverUrl: _serverUrlController.text,
        pairingCode: _pairingCodeController.text,
        deviceName: _deviceNameController.text,
      );
      if (!mounted) return;
      _pairingCodeController.clear();
      if (_deviceNameController.text.trim().isEmpty) {
        _deviceNameController.text = paired.deviceName;
      }
      final l10n = context.l10n;
      setState(() {
        _noticeTone = SettingsTone.success;
        _notice = l10n.relayPairedAs(paired.deviceName, paired.deviceId);
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = err.toString();
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connect() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final rawUrl = _serverUrlController.text.trim();
      if (rawUrl.isNotEmpty && rawUrl != widget.settingsService.settings.hubRelayUrl) {
        await widget.settingsService.setHubRelayConfig(url: rawUrl);
      }
      await widget.settingsService.setHubRelayConfig(enabled: true);
      await widget.hubRelayService.connect();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _inspectedSession = null;
    });
    try {
      await widget.settingsService.setHubRelayConfig(enabled: false);
      await widget.hubRelayService.disconnect(clearError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unpair() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _inspectedSession = null;
      _mintedCode = null;
      _notice = null;
    });
    try {
      await widget.hubRelayService.unpair();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _mintPairingCode() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final minted = await widget.hubRelayService.mintPairingCode();
      if (!mounted) return;
      setState(() => _mintedCode = minted);
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = err.toString();
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyMintedCode(String code) async {
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    setState(() {
      _noticeTone = SettingsTone.success;
      _notice = context.l10n.relayCodeCopiedNotice;
    });
  }

  void _inspectRemoteSession(String nodeId, String sessionId) {
    final openInMain = widget.onOpenRemoteSession;
    if (openInMain != null) {
      openInMain(nodeId, sessionId);
      return;
    }
    final prev = _inspectedSession;
    if (prev != null &&
        (prev.nodeId != nodeId || prev.sessionId != sessionId)) {
      widget.hubRelayService.unsubscribeRemoteSession(
        prev.nodeId,
        prev.sessionId,
      );
    }
    widget.hubRelayService.subscribeRemoteSession(nodeId, sessionId);
    setState(() {
      _inspectedSession = (nodeId: nodeId, sessionId: sessionId);
    });
  }

  Future<void> _createRemoteSession(String nodeId) async {
    if (_busy) return;
    final createHandler = widget.onCreateRemoteSession;
    if (createHandler != null) {
      await createHandler(nodeId);
      return;
    }
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final created = await widget.hubRelayService.createRemoteSession(
        nodeId: nodeId,
      );
      if (!mounted) return;
      _inspectRemoteSession(nodeId, created.id);
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = err.toString();
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _closeInspector() {
    final prev = _inspectedSession;
    if (prev != null) {
      widget.hubRelayService.unsubscribeRemoteSession(
        prev.nodeId,
        prev.sessionId,
      );
    }
    setState(() => _inspectedSession = null);
  }

  void _sendRemotePrompt() {
    final target = _inspectedSession;
    final text = _remotePromptController.text.trim();
    if (target == null || text.isEmpty) return;
    try {
      widget.hubRelayService.sendRemotePrompt(
        nodeId: target.nodeId,
        sessionId: target.sessionId,
        prompt: text,
      );
      _remotePromptController.clear();
    } catch (err) {
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = err.toString();
      });
    }
  }

  (String label, SettingsTone tone) _statusBadgeMeta(
    AppLocalizations l10n,
    HubRelayConnectionState state,
  ) => switch (state) {
    HubRelayConnectionState.connected => (
      l10n.relayStatusConnected,
      SettingsTone.success,
    ),
    HubRelayConnectionState.connecting => (
      l10n.relayStatusConnecting,
      SettingsTone.accent,
    ),
    HubRelayConnectionState.error => (
      l10n.relayStatusError,
      SettingsTone.danger,
    ),
    HubRelayConnectionState.disconnected => (
      l10n.relayStatusDisconnected,
      SettingsTone.neutral,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;

    return ListenableBuilder(
      listenable: _mergedListenable,
      builder: (context, _) {
        final settings = widget.settingsService.settings;
        final relay = widget.hubRelayService;
        final (statusLabel, statusTone) = _statusBadgeMeta(
          l10n,
          relay.connectionState,
        );
        final remoteNodes = relay.remoteNodes;
        final inspected = _inspectedSession;
        final mirror = inspected != null
            ? relay.mirrorFor(inspected.nodeId, inspected.sessionId)
            : null;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_notice != null) ...[
              SettingsNoticeBanner(
                tone: _noticeTone,
                message: _notice!,
                onDismiss: () => setState(() => _notice = null),
              ),
              const SizedBox(height: 12),
            ] else if (relay.lastError != null &&
                relay.lastError!.isNotEmpty) ...[
              SettingsNoticeBanner(
                tone: SettingsTone.danger,
                message: relay.lastError!,
              ),
              const SizedBox(height: 12),
            ],
            SettingsSectionCard(
              eyebrow: l10n.relayConnectionEyebrow,
              title: l10n.relayConnectionTitle,
              description: l10n.relayConnectionDesc,
              trailing: SettingsStatusBadge(
                label: statusLabel,
                tone: statusTone,
                showDot: true,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: SettingsTextField(
                          controller: _serverUrlController,
                          hintText: l10n.relayServerUrlHint,
                          leadingIcon: Icons.cloud_outlined,
                          mono: true,
                          showClear: true,
                        ),
                      ),
                      const SizedBox(width: 8),
                      SettingsButton(
                        label: l10n.relayTestButton,
                        icon: Icons.network_check_rounded,
                        onTap: _busy ? null : () => unawaited(_testHealth()),
                      ),
                    ],
                  ),
                  if (!settings.hasHubRelayPairing) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: SettingsTextField(
                            controller: _pairingCodeController,
                            hintText: l10n.relayPairingCodeHint,
                            leadingIcon: Icons.vpn_key_outlined,
                            mono: true,
                            onSubmitted: (_) => unawaited(_pairAndConnect()),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SettingsTextField(
                            controller: _deviceNameController,
                            hintText: l10n.relayDeviceNameHint,
                            leadingIcon: Icons.devices_outlined,
                            onSubmitted: (_) => unawaited(_pairAndConnect()),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: SettingsButton(
                        label: l10n.relayPairAndConnectButton,
                        icon: Icons.link_rounded,
                        variant: SettingsButtonVariant.primary,
                        onTap: _busy ? null : () => unawaited(_pairAndConnect()),
                      ),
                    ),
                  ] else ...[
                    const SettingsCardDivider(),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.relayPairedAs(
                              settings.hubRelayDeviceName.isNotEmpty
                                  ? settings.hubRelayDeviceName
                                  : 'Polyglot Desktop',
                              settings.hubRelayDeviceId,
                            ),
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 12,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (relay.isConnected)
                          SettingsButton(
                            label: l10n.relayDisconnectButton,
                            icon: Icons.link_off_rounded,
                            onTap: _busy
                                ? null
                                : () => unawaited(_disconnect()),
                          )
                        else
                          SettingsButton(
                            label: l10n.relayConnectButton,
                            icon: Icons.link_rounded,
                            variant: SettingsButtonVariant.primary,
                            onTap: _busy ? null : () => unawaited(_connect()),
                          ),
                        const SizedBox(width: 6),
                        SettingsButton(
                          label: l10n.relayUnpairButton,
                          icon: Icons.delete_outline_rounded,
                          onTap: _busy ? null : () => unawaited(_unpair()),
                        ),
                      ],
                    ),
                    const SettingsCardDivider(),
                    SettingsToggleRow(
                      title: l10n.relayShareNodeTitle,
                      subtitle: l10n.relayShareNodeSubtitle,
                      value: settings.hubRelayShareLocalNode,
                      onChanged: (v) =>
                          unawaited(relay.setShareLocalNode(v)),
                    ),
                    const SettingsCardDivider(),
                    Row(
                      children: [
                        SettingsButton(
                          label: l10n.relayGenerateCodeButton,
                          icon: Icons.vpn_key_outlined,
                          onTap: _busy
                              ? null
                              : () => unawaited(_mintPairingCode()),
                        ),
                        if (_mintedCode != null) ...[
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '${l10n.relayGeneratedCodeLabel} ${_mintedCode!.pairingCode}',
                              style: PolyglotTypography.monoBadge(
                                colors.textPrimary,
                                size: 11.5,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          SettingsButton(
                            label: l10n.relayCopyCodeButton,
                            icon: Icons.copy_rounded,
                            onTap: () => unawaited(
                              _copyMintedCode(_mintedCode!.pairingCode),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
            if (relay.isConnected) ...[
              const SizedBox(height: 14),
              SettingsSectionCard(
                eyebrow: l10n.relayNodesEyebrow,
                title: l10n.relayNodesTitle,
                description: l10n.relayNodesDesc,
                trailing: SettingsButton(
                  label: l10n.relayRefreshNodesButton,
                  icon: Icons.refresh_rounded,
                  onTap: () => unawaited(relay.refreshNodes()),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (remoteNodes.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          l10n.relayNoRemoteNodes,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 12,
                          ),
                        ),
                      )
                    else
                      for (var i = 0; i < remoteNodes.length; i++) ...[
                        if (i > 0) const SettingsCardDivider(),
                        _buildRemoteNodeRow(
                          context,
                          colors,
                          l10n,
                          remoteNodes[i],
                        ),
                      ],
                    if (mirror != null) ...[
                      const SettingsCardDivider(),
                      _buildRemoteSessionInspector(
                        context,
                        colors,
                        l10n,
                        mirror,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildRemoteNodeRow(
    BuildContext context,
    PolyglotColors colors,
    AppLocalizations l10n,
    HubNodeInfo node,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              Icons.computer_rounded,
              size: 15,
              color: colors.textSecondary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${node.name}${node.platform.isNotEmpty ? ' · ${node.platform}' : ''}',
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                  weight: FontWeight.w600,
                ),
              ),
            ),
            SettingsStatusBadge(
              label: l10n.relayNodeSessionsCount(node.sessions.length),
              tone: node.online ? SettingsTone.success : SettingsTone.neutral,
              showDot: true,
            ),
            const SizedBox(width: 8),
            SettingsButton(
              label: l10n.relayNewRemoteSessionButton,
              icon: Icons.add_rounded,
              onTap: _busy ? null : () => unawaited(_createRemoteSession(node.nodeId)),
            ),
          ],
        ),
        if (node.sessions.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final session in node.sessions)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  const SizedBox(width: 22),
                  Expanded(
                    child: Text(
                      '${session.title} (${session.status})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 12,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SettingsButton(
                    label: widget.onOpenRemoteSession != null
                        ? l10n.relayOpenInWorkspaceButton
                        : l10n.relayInspectButton,
                    icon: Icons.open_in_new_rounded,
                    onTap: () => _inspectRemoteSession(node.nodeId, session.id),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildRemoteSessionInspector(
    BuildContext context,
    PolyglotColors colors,
    AppLocalizations l10n,
    RemoteSessionMirror mirror,
  ) {
    final relay = widget.hubRelayService;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  mirror.header?.title ?? mirror.sessionId,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              SettingsStatusBadge(
                label: mirror.status,
                tone: mirror.status == 'running'
                    ? SettingsTone.accent
                    : SettingsTone.neutral,
              ),
              const SizedBox(width: 8),
              SettingsButton(
                label: l10n.relayUnsubscribeButton,
                icon: Icons.close_rounded,
                onTap: _closeInspector,
              ),
            ],
          ),
          if (mirror.pendingApprovals.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final approval in mirror.pendingApprovals)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colors.bgCanvas,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: colors.borderStrong),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${l10n.relayPendingApprovalTitle}: '
                      '${approval.permission?.title ?? approval.permission?.toolName ?? approval.kind}',
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12,
                        weight: FontWeight.w600,
                      ),
                    ),
                    if (approval.permission?.commandPreview != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        approval.permission!.commandPreview!,
                        style: PolyglotTypography.monoBadge(
                          colors.textSecondary,
                          size: 11,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final opt
                            in approval.permission?.options ??
                                const <HubRemotePermissionOption>[])
                          SettingsButton(
                            label: opt.name,
                            variant: opt.kind.startsWith('allow')
                                ? SettingsButtonVariant.primary
                                : SettingsButtonVariant.secondary,
                            onTap: () => relay.decideRemoteApproval(
                              approvalId: approval.approvalId,
                              nodeId: approval.nodeId,
                              sessionId: approval.sessionId,
                              outcome: HubApprovalOutcome.permissionSelected(
                                opt.optionId,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 200),
            child: mirror.entries.isEmpty
                ? Text(
                    l10n.relayNoTranscriptEntries,
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 11.5,
                    ),
                  )
                : ListView.separated(
                    shrinkWrap: true,
                    itemCount: mirror.entries.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (context, idx) {
                      final entry = mirror.entries[idx];
                      final body = entry.text.isNotEmpty
                          ? entry.text
                          : (entry.title ?? entry.command ?? entry.type);
                      return Text(
                        '[${entry.type}] $body',
                        style: PolyglotTypography.uiLabel(
                          entry.type == 'user_prompt'
                              ? colors.textPrimary
                              : colors.textSecondary,
                          size: 11.5,
                        ),
                      );
                    },
                  ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: SettingsTextField(
                  controller: _remotePromptController,
                  hintText: l10n.relayRemotePromptHint,
                  onSubmitted: (_) => _sendRemotePrompt(),
                ),
              ),
              const SizedBox(width: 8),
              SettingsButton(
                label: l10n.relaySendPromptButton,
                icon: Icons.send_rounded,
                variant: SettingsButtonVariant.primary,
                onTap: _sendRemotePrompt,
              ),
              const SizedBox(width: 6),
              SettingsButton(
                label: l10n.relayCancelTurnButton,
                icon: Icons.stop_rounded,
                onTap: () => relay.cancelRemoteTurn(
                  nodeId: mirror.nodeId,
                  sessionId: mirror.sessionId,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
