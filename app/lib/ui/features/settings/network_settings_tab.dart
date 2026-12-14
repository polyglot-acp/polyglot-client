import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../infra/managed_cdp_browser.dart';
import '../../../infra/process_runner.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/built_in_browser_service.dart';
import '../../design/polyglot_theme.dart';
import 'settings_primitives.dart';

/// Settings tab for application-wide proxy configuration (`socks5h://`,
/// `socks5://`, `http://`, `https://`), Built-in Browser proxy opt-in/out, and
/// Built-in Browser direct/bypass allowlist rules.
final class NetworkSettingsTab extends StatefulWidget {
  const NetworkSettingsTab({
    super.key,
    required this.settingsService,
    this.browserService,
  });

  final SettingsService settingsService;
  final BuiltInBrowserService? browserService;

  @override
  State<NetworkSettingsTab> createState() => _NetworkSettingsTabState();
}

final class _NetworkSettingsTabState extends State<NetworkSettingsTab> {
  late final TextEditingController _proxyUrlController;
  late final TextEditingController _bypassInputController;
  late Listenable _mergedListenable;

  String? _statusNotice;
  SettingsTone _statusTone = SettingsTone.accent;
  bool _browserNeedsRestart = false;
  bool _restartingBrowser = false;
  bool _probingProxy = false;
  ProxyProbeResult? _probeResult;

  @override
  void initState() {
    super.initState();
    _rebuildMergedListenable();
    _proxyUrlController = TextEditingController(
      text: widget.settingsService.settings.proxyUrl,
    );
    _bypassInputController = TextEditingController();
    final initialSettings = widget.settingsService.settings;
    if (initialSettings.proxyMode == AppProxyMode.custom &&
        initialSettings.proxyUrl.trim().isNotEmpty) {
      unawaited(_probeProxy(initialSettings.proxyUrl, quietOnSuccess: true));
    }
  }

  void _rebuildMergedListenable() {
    final browser = widget.browserService;
    _mergedListenable = browser != null
        ? Listenable.merge([widget.settingsService, browser])
        : widget.settingsService;
  }

  @override
  void didUpdateWidget(covariant NetworkSettingsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settingsService != widget.settingsService ||
        oldWidget.browserService != widget.browserService) {
      _rebuildMergedListenable();
    }
  }

  @override
  void dispose() {
    _proxyUrlController.dispose();
    _bypassInputController.dispose();
    super.dispose();
  }

  bool get _isManagedBrowserRunning {
    final browser = widget.browserService;
    if (browser == null) return false;
    return browser.cdpEngine.isRunning && !browser.cdpEngine.isExternalAttached;
  }

  void _markBrowserRestartIfRunning() {
    if (_isManagedBrowserRunning) {
      _browserNeedsRestart = true;
    }
  }

  Future<void> _probeProxy(
    String rawUrl, {
    bool quietOnSuccess = false,
  }) async {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      if (mounted) {
        setState(() {
          _probingProxy = false;
          _probeResult = null;
        });
      }
      return;
    }
    if (mounted) {
      setState(() => _probingProxy = true);
    }
    final result = await DesktopShellEnvironment.probeProxyReachability(
      trimmed,
    );
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _probingProxy = false;
      _probeResult = result;
      if (!result.ok) {
        _statusTone = SettingsTone.warning;
        _statusNotice = l10n.networkProxyUnreachable(
          trimmed,
          result.reason ?? 'unreachable',
        );
      } else if (!quietOnSuccess) {
        _statusTone = SettingsTone.success;
        _statusNotice = l10n.networkProxyReachable(
          trimmed,
          result.latencyMs ?? 0,
        );
      }
    });
  }

  Future<void> _saveProxyUrl() async {
    final raw = _proxyUrlController.text.trim();
    await widget.settingsService.setProxyUrl(raw);
    if (raw.isNotEmpty &&
        widget.settingsService.settings.proxyMode != AppProxyMode.custom) {
      await widget.settingsService.setProxyMode(AppProxyMode.custom);
    }
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _markBrowserRestartIfRunning();
      _probeResult = null;
      _statusTone = raw.isEmpty ? SettingsTone.neutral : SettingsTone.success;
      _statusNotice = raw.isEmpty
          ? l10n.networkNoticeCleared
          : l10n.networkNoticeSaved(raw);
    });
    if (raw.isNotEmpty) {
      unawaited(_probeProxy(raw, quietOnSuccess: true));
    }
  }

  Future<void> _selectProxyMode(AppProxyMode mode) async {
    final raw = _proxyUrlController.text.trim();
    if (raw != widget.settingsService.settings.proxyUrl) {
      await widget.settingsService.setProxyUrl(raw);
    }
    await widget.settingsService.setProxyMode(mode);
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _markBrowserRestartIfRunning();
      if (mode != AppProxyMode.custom) {
        _probeResult = null;
      }
      _statusTone = SettingsTone.accent;
      _statusNotice = switch (mode) {
        AppProxyMode.custom =>
          raw.isEmpty
              ? l10n.networkNoticeEnabledEmpty
              : l10n.networkNoticeEnabled(raw),
        AppProxyMode.direct => l10n.networkNoticeDirect,
        AppProxyMode.inherit => l10n.networkNoticeDisabled,
      };
    });
    if (mode == AppProxyMode.custom && raw.isNotEmpty) {
      unawaited(_probeProxy(raw, quietOnSuccess: true));
    }
  }

  Future<void> _toggleBrowserProxy(bool apply) async {
    await widget.settingsService.setProxyApplyToBuiltInBrowser(apply);
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _markBrowserRestartIfRunning();
      _statusTone = SettingsTone.accent;
      _statusNotice = apply
          ? l10n.networkNoticeBrowserProxyOn
          : l10n.networkNoticeBrowserProxyOff;
    });
  }

  Future<void> _addBypassDomains() async {
    final raw = _bypassInputController.text.trim();
    if (raw.isEmpty) return;
    final parts = raw
        .split(RegExp(r'[\s,;]+'))
        .map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (parts.isEmpty) return;

    final existing = widget.settingsService.settings.builtInBrowserProxyBypassDomains;
    await widget.settingsService.setBuiltInBrowserProxyBypassDomains(<String>[
      ...existing,
      ...parts,
    ]);
    _bypassInputController.clear();
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _markBrowserRestartIfRunning();
      _statusTone = SettingsTone.success;
      _statusNotice = l10n.networkNoticeBypassAdded(parts.join(', '));
    });
  }

  Future<void> _removeBypassDomain(String domain) async {
    final next = widget.settingsService.settings.builtInBrowserProxyBypassDomains
        .where((d) => d != domain)
        .toList(growable: false);
    await widget.settingsService.setBuiltInBrowserProxyBypassDomains(next);
    if (!mounted) return;
    setState(() {
      _markBrowserRestartIfRunning();
    });
  }

  Future<void> _restartBuiltInBrowser() async {
    final browser = widget.browserService;
    if (browser == null || _restartingBrowser) return;
    setState(() => _restartingBrowser = true);
    final ok = await browser.restartEngineForProxyChange();
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _restartingBrowser = false;
      if (ok) {
        _browserNeedsRestart = false;
      }
      _statusTone = ok ? SettingsTone.success : SettingsTone.warning;
      _statusNotice = ok
          ? l10n.networkNoticeBrowserRestarted
          : (browser.lastError ?? l10n.networkNoticeBrowserRestartFailed);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final shellProxy = DesktopShellEnvironment.shellDetectedProxyUrl;

    return ListenableBuilder(
      listenable: _mergedListenable,
      builder: (context, _) {
        final settings = widget.settingsService.settings;
        final activeUrl = settings.effectiveProxyUrl;
        final normalizedChromiumUrl = activeUrl != null
            ? ManagedCdpBrowserEngine.normalizeChromiumProxyServer(activeUrl)
            : null;
        final bypassList = settings.builtInBrowserProxyBypassDomains;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_statusNotice != null) ...[
              SettingsNoticeBanner(
                tone: _statusTone,
                message: _statusNotice!,
                onDismiss: () => setState(() => _statusNotice = null),
              ),
              const SizedBox(height: 12),
            ],
            SettingsSectionCard(
              eyebrow: l10n.networkProxyEyebrow,
              title: l10n.networkProxyTitle,
              description: l10n.networkProxyDesc,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.networkProxyModeTitle,
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 12.5,
                                weight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              switch (settings.proxyMode) {
                                AppProxyMode.inherit =>
                                  l10n.networkProxyModeInheritDesc,
                                AppProxyMode.custom =>
                                  l10n.networkProxyModeCustomDesc,
                                AppProxyMode.direct =>
                                  l10n.networkProxyModeDirectDesc,
                              },
                              style: PolyglotTypography.uiLabel(
                                colors.textMuted,
                                size: 11,
                                weight: FontWeight.w400,
                              ).copyWith(height: 1.4),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SettingsSegmentedControl<AppProxyMode>(
                    value: settings.proxyMode,
                    expand: true,
                    items: <(AppProxyMode, String)>[
                      (AppProxyMode.inherit, l10n.networkProxyModeInherit),
                      (AppProxyMode.custom, l10n.networkProxyModeCustom),
                      (AppProxyMode.direct, l10n.networkProxyModeDirect),
                    ],
                    onChanged: (mode) => unawaited(_selectProxyMode(mode)),
                  ),
                  const SettingsCardDivider(),
                  Row(
                    children: [
                      Expanded(
                        child: SettingsTextField(
                          controller: _proxyUrlController,
                          hintText: l10n.networkProxyHint,
                          leadingIcon: Icons.lan_outlined,
                          mono: true,
                          showClear: true,
                          onSubmitted: (_) => unawaited(_saveProxyUrl()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SettingsButton(
                        label: _probingProxy
                            ? l10n.networkTestingProxy
                            : l10n.networkTestProxy,
                        icon: Icons.network_check_rounded,
                        variant: SettingsButtonVariant.secondary,
                        loading: _probingProxy,
                        onTap: _probingProxy
                            ? null
                            : () => unawaited(
                                _probeProxy(_proxyUrlController.text),
                              ),
                      ),
                      const SizedBox(width: 8),
                      SettingsButton(
                        label: l10n.commonSave,
                        icon: Icons.check_rounded,
                        variant: SettingsButtonVariant.primary,
                        onTap: () => unawaited(_saveProxyUrl()),
                      ),
                    ],
                  ),
                  if (_probeResult != null && !_probeResult!.ok) ...[
                    const SizedBox(height: 8),
                    SettingsNoticeBanner(
                      tone: SettingsTone.warning,
                      message: l10n.networkProxyUnreachable(
                        _probeResult!.proxyUrl,
                        _probeResult!.reason ?? 'unreachable',
                      ),
                    ),
                  ],
                  if (shellProxy != null &&
                      shellProxy != _proxyUrlController.text.trim()) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          l10n.networkShellEnvDetected,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11,
                          ),
                        ),
                        SettingsFilterChip(
                          label: l10n.networkUseShellProxy(shellProxy),
                          mono: true,
                          onTap: () {
                            _proxyUrlController.text = shellProxy;
                            unawaited(_saveProxyUrl());
                          },
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 8),
                  Text(
                    l10n.networkProxyExternalBrowserNote,
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 11,
                      weight: FontWeight.w400,
                    ).copyWith(height: 1.4),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            SettingsSectionCard(
              eyebrow: l10n.networkBrowserEyebrow,
              title: l10n.networkBrowserTitle,
              description: l10n.networkBrowserDesc,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SettingsToggleRow(
                    title: l10n.networkApplyBrowserProxyTitle,
                    subtitle: settings.proxyMode == AppProxyMode.direct
                        ? l10n.networkApplyBrowserProxyForcedDirect
                        : settings.proxyApplyToBuiltInBrowser
                        ? (normalizedChromiumUrl != null
                              ? l10n.networkApplyBrowserProxyUsingUrl(
                                  normalizedChromiumUrl,
                                )
                              : l10n.networkApplyBrowserProxyWhenEnabled)
                        : l10n.networkApplyBrowserProxyDirect,
                    value:
                        settings.proxyMode != AppProxyMode.direct &&
                        settings.proxyApplyToBuiltInBrowser,
                    onChanged: settings.proxyMode == AppProxyMode.direct
                        ? null
                        : (v) => unawaited(_toggleBrowserProxy(v)),
                  ),
                  AnimatedSize(
                    duration: PolyglotMotion.fast(context),
                    curve: PolyglotMotion.easeOut,
                    alignment: Alignment.topLeft,
                    child:
                        (settings.proxyMode == AppProxyMode.direct ||
                            !settings.proxyApplyToBuiltInBrowser)
                        ? const SizedBox.shrink()
                        : Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Container(
                              padding: const EdgeInsets.only(left: 12),
                              decoration: BoxDecoration(
                                border: Border(
                                  left: BorderSide(
                                    color: colors.borderSubtle.withValues(
                                      alpha: 0.8,
                                    ),
                                    width: 2,
                                  ),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    l10n.networkBypassTitle,
                                    style: PolyglotTypography.uiLabel(
                                      colors.textPrimary,
                                      size: 12,
                                      weight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    l10n.networkBypassDesc,
                                    style: PolyglotTypography.uiLabel(
                                      colors.textMuted,
                                      size: 11,
                                      weight: FontWeight.w400,
                                    ).copyWith(height: 1.4),
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: SettingsTextField(
                                          controller: _bypassInputController,
                                          hintText:
                                              '192.0.2.10, *.internal.corp',
                                          leadingIcon: Icons.shield_outlined,
                                          mono: true,
                                          showClear: true,
                                          onSubmitted: (_) =>
                                              unawaited(_addBypassDomains()),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      SettingsButton(
                                        label: l10n.commonAdd,
                                        icon: Icons.add_rounded,
                                        variant:
                                            SettingsButtonVariant.secondary,
                                        onTap: () =>
                                            unawaited(_addBypassDomains()),
                                      ),
                                    ],
                                  ),
                                  if (bypassList.isNotEmpty) ...[
                                    const SizedBox(height: 10),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        for (final domain in bypassList)
                                          SettingsFilterChip(
                                            label: domain,
                                            mono: true,
                                            onRemove: () => unawaited(
                                              _removeBypassDomain(domain),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                  ),
                  if (_isManagedBrowserRunning) ...[
                    const SettingsCardDivider(),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _browserNeedsRestart
                                ? l10n.networkBrowserNeedsRestart
                                : l10n.networkBrowserRunningNote,
                            style: PolyglotTypography.uiLabel(
                              _browserNeedsRestart
                                  ? colors.accentPrimary
                                  : colors.textMuted,
                              size: 11,
                              weight: _browserNeedsRestart
                                  ? FontWeight.w500
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SettingsButton(
                          label: _restartingBrowser
                              ? l10n.networkRestartingBrowser
                              : l10n.networkRestartBrowser,
                          icon: Icons.refresh_rounded,
                          variant: _browserNeedsRestart
                              ? SettingsButtonVariant.primary
                              : SettingsButtonVariant.secondary,
                          compact: true,
                          loading: _restartingBrowser,
                          onTap: _restartingBrowser
                              ? null
                              : () => unawaited(_restartBuiltInBrowser()),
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
}
