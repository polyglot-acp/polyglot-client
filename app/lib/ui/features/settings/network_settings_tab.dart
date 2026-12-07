import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../infra/managed_cdp_browser.dart';
import '../../../infra/process_runner.dart';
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

  @override
  void initState() {
    super.initState();
    _rebuildMergedListenable();
    _proxyUrlController = TextEditingController(
      text: widget.settingsService.settings.proxyUrl,
    );
    _bypassInputController = TextEditingController();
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

  Future<void> _saveProxyUrl() async {
    final raw = _proxyUrlController.text.trim();
    await widget.settingsService.setProxyUrl(raw);
    if (raw.isNotEmpty && !widget.settingsService.settings.proxyEnabled) {
      await widget.settingsService.setProxyEnabled(true);
    }
    if (!mounted) return;
    setState(() {
      _markBrowserRestartIfRunning();
      _statusTone = raw.isEmpty ? SettingsTone.neutral : SettingsTone.success;
      _statusNotice = raw.isEmpty
          ? 'Cleared custom proxy URL. Polyglot will inherit your shell environment.'
          : 'Saved proxy $raw. New ACP agent sessions use it automatically.';
    });
  }

  Future<void> _toggleProxyEnabled(bool enabled) async {
    final raw = _proxyUrlController.text.trim();
    if (raw != widget.settingsService.settings.proxyUrl) {
      await widget.settingsService.setProxyUrl(raw);
    }
    await widget.settingsService.setProxyEnabled(enabled);
    if (!mounted) return;
    setState(() {
      _markBrowserRestartIfRunning();
      _statusTone = SettingsTone.accent;
      _statusNotice = enabled
          ? (raw.isEmpty
                ? 'Custom proxy enabled — enter a proxy URL below (e.g. socks5h://127.0.0.1:17890).'
                : 'Custom proxy enabled ($raw).')
          : 'Custom proxy disabled. Polyglot will inherit your shell environment.';
    });
  }

  Future<void> _toggleBrowserProxy(bool apply) async {
    await widget.settingsService.setProxyApplyToBuiltInBrowser(apply);
    if (!mounted) return;
    setState(() {
      _markBrowserRestartIfRunning();
      _statusTone = SettingsTone.accent;
      _statusNotice = apply
          ? 'Built-in Browser will route traffic through the proxy (except bypass allowlist entries).'
          : 'Built-in Browser will connect directly (--no-proxy-server), bypassing app and shell proxies.';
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
    setState(() {
      _markBrowserRestartIfRunning();
      _statusTone = SettingsTone.success;
      _statusNotice =
          'Added ${parts.join(', ')} to the Built-in Browser direct bypass allowlist.';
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
    setState(() {
      _restartingBrowser = false;
      if (ok) {
        _browserNeedsRestart = false;
      }
      _statusTone = ok ? SettingsTone.success : SettingsTone.warning;
      _statusNotice = ok
          ? 'Restarted Built-in Browser with the updated proxy configuration.'
          : (browser.lastError ?? 'Could not restart Built-in Browser.');
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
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
              eyebrow: 'PROXY',
              title: 'Application Proxy',
              description:
                  'Configure a SOCKS5 or HTTP proxy (identical to launching with HTTPS_PROXY / ALL_PROXY). Applies to ACP agent processes and optionally to the Built-in Browser.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SettingsToggleRow(
                    title: 'Enable custom proxy',
                    subtitle:
                        'Injects HTTP_PROXY, HTTPS_PROXY, and ALL_PROXY into spawned ACP agents',
                    value: settings.proxyEnabled,
                    onChanged: (v) => unawaited(_toggleProxyEnabled(v)),
                  ),
                  const SettingsCardDivider(),
                  Row(
                    children: [
                      Expanded(
                        child: SettingsTextField(
                          controller: _proxyUrlController,
                          hintText:
                              'socks5h://127.0.0.1:17890 or http://127.0.0.1:7890',
                          leadingIcon: Icons.lan_outlined,
                          mono: true,
                          showClear: true,
                          onSubmitted: (_) => unawaited(_saveProxyUrl()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SettingsButton(
                        label: 'Save',
                        icon: Icons.check_rounded,
                        variant: SettingsButtonVariant.primary,
                        onTap: () => unawaited(_saveProxyUrl()),
                      ),
                    ],
                  ),
                  if (shellProxy != null &&
                      shellProxy != _proxyUrlController.text.trim()) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Shell env detected:',
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11,
                          ),
                        ),
                        SettingsFilterChip(
                          label: 'Use $shellProxy',
                          mono: true,
                          onTap: () {
                            _proxyUrlController.text = shellProxy;
                            unawaited(_saveProxyUrl());
                          },
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
            SettingsSectionCard(
              eyebrow: 'BUILT-IN BROWSER',
              title: 'Browser Proxy & Direct Allowlist',
              description:
                  'Choose whether Polyglot\'s side-panel browser uses the proxy above, and list intranet hosts or domains that should always bypass the proxy.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SettingsToggleRow(
                    title: 'Apply proxy to Built-in Browser',
                    subtitle: settings.proxyApplyToBuiltInBrowser
                        ? (normalizedChromiumUrl != null
                              ? 'Chromium launches with --proxy-server=$normalizedChromiumUrl'
                              : 'Uses the proxy URL above when enabled')
                        : 'Built-in Browser connects directly (--no-proxy-server)',
                    value: settings.proxyApplyToBuiltInBrowser,
                    onChanged: (v) => unawaited(_toggleBrowserProxy(v)),
                  ),
                  AnimatedSize(
                    duration: PolyglotMotion.fast(context),
                    curve: PolyglotMotion.easeOut,
                    alignment: Alignment.topLeft,
                    child: !settings.proxyApplyToBuiltInBrowser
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
                                    'Direct / No-Proxy Allowlist (Built-in Browser)',
                                    style: PolyglotTypography.uiLabel(
                                      colors.textPrimary,
                                      size: 12,
                                      weight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    'Hosts, IPs, or wildcards that bypass the proxy (e.g. 192.0.2.10, *.internal.example). Loopback (localhost, 127.0.0.1, ::1) is always bypassed automatically.',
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
                                        label: 'Add',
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
                                ? 'Built-in Browser is running with previous proxy flags. Restart it to apply your changes now.'
                                : 'Built-in Browser is running. Restart it anytime to reload proxy flags.',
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
                              ? 'Restarting…'
                              : 'Restart Browser',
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
