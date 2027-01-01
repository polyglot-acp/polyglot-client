import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/hub_protocol.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/hub_relay_service.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../shell/remote_nodes_dialog.dart';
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
  late final TextEditingController _irohRelayUrlController;
  late final TextEditingController _pairingCodeController;
  late final TextEditingController _deviceNameController;
  late final TextEditingController _nodeSearchController;
  late Listenable _mergedListenable;

  bool _busy = false;
  String? _notice;
  SettingsTone _noticeTone = SettingsTone.accent;
  HubPairingCodeResponse? _mintedCode;
  String _nodeSearchQuery = '';

  static const int _kShowNodeSearchThreshold = 3;
  static const int _kMaxInlineNodes = 5;
  static const double _kNodeRowHeight = 52;

  @override
  void initState() {
    super.initState();
    final settings = widget.settingsService.settings;
    _serverUrlController = TextEditingController(
      text: settings.hubRelayUrl.isNotEmpty
          ? settings.hubRelayUrl
          : 'http://127.0.0.1:8787',
    );
    _irohRelayUrlController = TextEditingController(
      text: settings.irohRelayUrl,
    );
    _pairingCodeController = TextEditingController();
    _deviceNameController = TextEditingController(
      text: settings.hubRelayDeviceName,
    );
    _nodeSearchController = TextEditingController();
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
    _irohRelayUrlController.dispose();
    _pairingCodeController.dispose();
    _deviceNameController.dispose();
    _nodeSearchController.dispose();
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

  Future<void> _saveIrohRelayUrl() async {
    if (_busy) return;
    final raw = _irohRelayUrlController.text.trim();
    if (AppSettings.tryNormalizeIrohRelayUrl(raw) == null) {
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice = context.l10n.relayIrohRelayUrlInvalidError;
      });
      return;
    }
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      await widget.hubRelayService.setIrohRelayUrl(raw);
      if (!mounted) return;
      _irohRelayUrlController.text = widget.settingsService.settings.irohRelayUrl;
      setState(() {
        _noticeTone = SettingsTone.success;
        _notice = context.l10n.relayIrohRelayUrlSavedNotice;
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

  Future<void> _copyMintedCode(String code) async {
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    setState(() {
      _noticeTone = SettingsTone.success;
      _notice = context.l10n.relayCodeCopiedNotice;
    });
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
                    Text(
                      l10n.relayIrohRelayUrlTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.relayIrohRelayUrlSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: SettingsTextField(
                            controller: _irohRelayUrlController,
                            hintText: l10n.relayIrohRelayUrlHint,
                            leadingIcon: Icons.hub_outlined,
                            mono: true,
                            showClear: true,
                            onSubmitted: (_) => unawaited(_saveIrohRelayUrl()),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SettingsButton(
                          label: l10n.relayIrohRelayUrlSaveButton,
                          icon: Icons.check_rounded,
                          onTap: _busy
                              ? null
                              : () => unawaited(_saveIrohRelayUrl()),
                        ),
                      ],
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
              Builder(
                builder: (context) {
                  final sortedNodes = sortRemoteNodesForDisplay(remoteNodes);
                  final onlineCount = sortedNodes.where((n) => n.online).length;
                  final tokens = _nodeSearchQuery
                      .trim()
                      .toLowerCase()
                      .split(RegExp(r'\s+'))
                      .where((t) => t.isNotEmpty)
                      .toList(growable: false);
                  final filteredNodes = tokens.isEmpty
                      ? sortedNodes
                      : sortedNodes
                            .where((n) => matchesRemoteNodeTokens(n, tokens))
                            .toList(growable: false);
                  final showSearch =
                      sortedNodes.length > _kShowNodeSearchThreshold;
                  final useVirtualizedList =
                      filteredNodes.length > _kMaxInlineNodes;

                  return SettingsSectionCard(
                    eyebrow: l10n.relayNodesEyebrow,
                    title: l10n.relayNodesTitle,
                    description: sortedNodes.isEmpty
                        ? l10n.relayNodesDesc
                        : (tokens.isEmpty
                              ? l10n.remoteNodesDialogSubtitle(
                                  onlineCount,
                                  sortedNodes.length,
                                )
                              : l10n.remoteNodesDialogMatching(
                                  filteredNodes.length,
                                  sortedNodes.length,
                                )),
                    trailing: SettingsButton(
                      label: l10n.relayRefreshNodesButton,
                      icon: Icons.refresh_rounded,
                      onTap: () => unawaited(relay.refreshNodes()),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (showSearch) ...[
                          Container(
                            height: 34,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: colors.bgCanvas,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: colors.borderSubtle.withValues(
                                  alpha: 0.9,
                                ),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  PolyglotIcons.search,
                                  size: 13.5,
                                  color: colors.textMuted,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextField(
                                    key: const ValueKey<String>(
                                      'relay-settings-node-search',
                                    ),
                                    controller: _nodeSearchController,
                                    onChanged: (v) =>
                                        setState(() => _nodeSearchQuery = v),
                                    style: PolyglotTypography.uiLabel(
                                      colors.textPrimary,
                                      size: 12,
                                      weight: FontWeight.w400,
                                    ),
                                    decoration: InputDecoration(
                                      isDense: true,
                                      border: InputBorder.none,
                                      contentPadding: EdgeInsets.zero,
                                      hintText: l10n.remoteNodesSearchHint,
                                      hintStyle: PolyglotTypography.uiLabel(
                                        colors.textMuted,
                                        size: 12,
                                        weight: FontWeight.w400,
                                      ),
                                    ),
                                  ),
                                ),
                                if (_nodeSearchQuery.isNotEmpty)
                                  MouseRegion(
                                    cursor: SystemMouseCursors.click,
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () {
                                        _nodeSearchController.clear();
                                        setState(() => _nodeSearchQuery = '');
                                      },
                                      child: Padding(
                                        padding: const EdgeInsets.only(left: 4),
                                        child: Icon(
                                          PolyglotIcons.close,
                                          size: 13,
                                          color: colors.textMuted,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                        ],
                        if (filteredNodes.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              sortedNodes.isEmpty
                                  ? l10n.relayNoRemoteNodes
                                  : l10n.remoteNodesNoMatches,
                              style: PolyglotTypography.uiLabel(
                                colors.textMuted,
                                size: 12,
                              ),
                            ),
                          )
                        else if (useVirtualizedList)
                          SizedBox(
                            height: math.min(
                              320.0,
                              filteredNodes.length * _kNodeRowHeight,
                            ),
                            child: ListView.separated(
                              padding: EdgeInsets.zero,
                              itemCount: filteredNodes.length,
                              separatorBuilder: (_, _) =>
                                  const SettingsCardDivider(),
                              itemBuilder: (context, i) => _buildRemoteNodeRow(
                                context,
                                colors,
                                l10n,
                                filteredNodes[i],
                              ),
                            ),
                          )
                        else
                          for (var i = 0; i < filteredNodes.length; i++) ...[
                            if (i > 0) const SettingsCardDivider(),
                            _buildRemoteNodeRow(
                              context,
                              colors,
                              l10n,
                              filteredNodes[i],
                            ),
                          ],
                      ],
                    ),
                  );
                },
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
    final subtitleParts = <String>[
      if (node.platform.isNotEmpty) node.platform,
      if (node.arch.isNotEmpty) node.arch,
      if (node.appVersion.isNotEmpty) 'v${node.appVersion}',
    ];
    return Row(
      children: [
        Icon(
          Icons.computer_rounded,
          size: 16,
          color: colors.textSecondary,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                node.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                  weight: FontWeight.w600,
                ),
              ),
              if (subtitleParts.isNotEmpty)
                Text(
                  subtitleParts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.monoBadge(
                    colors.textMuted,
                    size: 10.5,
                    weight: FontWeight.w400,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        SettingsStatusBadge(
          label: node.online
              ? l10n.relayStatusConnected
              : l10n.relayStatusDisconnected,
          tone: node.online ? SettingsTone.success : SettingsTone.neutral,
          showDot: true,
        ),
      ],
    );
  }
}
