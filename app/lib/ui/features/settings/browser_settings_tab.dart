import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/chromium_profile_importer.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/built_in_browser_service.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import 'settings_primitives.dart';

/// Result-oriented Settings tab for Polyglot's side-panel browser (`M4-J`),
/// AI web browsing mode, and optional Edge/Chrome bookmarks & login sharing.
final class BrowserSettingsTab extends StatefulWidget {
  const BrowserSettingsTab({
    super.key,
    required this.settingsService,
    required this.browserService,
    this.onDraftAgentPrompt,
  });

  final SettingsService settingsService;
  final BuiltInBrowserService browserService;

  /// Optional callback that closes Settings and prefills the active chat
  /// composer textarea so the user can press Enter to have their agent install
  /// missing Browser Use toolchains (Node.js, Playwright MCP, Chrome DevTools
  /// MCP, or Chromium).
  final ValueChanged<String>? onDraftAgentPrompt;

  static String nodeInstallCommand({bool? isMacOS}) => (isMacOS ?? Platform.isMacOS)
      ? 'brew install node'
      : 'winget install --id OpenJS.NodeJS.LTS -e --accept-source-agreements --accept-package-agreements';

  static String mcpToolchainCommand(BrowserMcpProvider provider) =>
      switch (provider) {
        BrowserMcpProvider.playwrightMcp =>
          'npx -y @playwright/mcp@latest --version',
        BrowserMcpProvider.chromeDevToolsMcp =>
          'npx -y chrome-devtools-mcp@latest --version',
        BrowserMcpProvider.builtIn => '',
      };

  static String chromiumInstallCommand({bool? isMacOS}) =>
      (isMacOS ?? Platform.isMacOS)
      ? 'brew install --cask google-chrome'
      : 'winget install --id Google.Chrome -e --accept-source-agreements --accept-package-agreements';

  static String buildBrowserToolchainSetupPrompt({
    required BrowserMcpProvider provider,
    required bool needsNode,
    bool? isMacOS,
  }) {
    final mac = isMacOS ?? Platform.isMacOS;
    final osName = mac ? 'macOS' : 'Windows';
    final modeName = switch (provider) {
      BrowserMcpProvider.playwrightMcp => 'Playwright MCP (@playwright/mcp)',
      BrowserMcpProvider.chromeDevToolsMcp =>
        'Chrome DevTools MCP (chrome-devtools-mcp)',
      BrowserMcpProvider.builtIn => 'Polyglot Built-in Browser',
    };
    final verifyCmd = mcpToolchainCommand(provider);
    if (needsNode) {
      final nodeCmd = nodeInstallCommand(isMacOS: mac);
      return 'Please install Node.js LTS on this $osName machine and set up $modeName so Polyglot Browser Use works cleanly.\n'
          '1. Install Node.js (if missing): $nodeCmd\n'
          '2. Verify `npx` is on PATH and warm up the MCP package: $verifyCmd\n'
          'Let me know once verified so I can click Check Again in Polyglot Settings → Browser.';
    }
    return 'Please pre-install and verify the $modeName toolchain on this $osName machine for Polyglot Browser Use.\n'
        'Run: $verifyCmd\n'
        '${provider == BrowserMcpProvider.playwrightMcp ? 'Also make sure Playwright\'s Chromium dependency (or system Chrome/Edge) is available so first launch is instant.\n' : ''}'
        'Report back once verified.';
  }

  static String buildChromiumSetupPrompt({bool? isMacOS}) {
    final mac = isMacOS ?? Platform.isMacOS;
    final osName = mac ? 'macOS' : 'Windows';
    final cmd = chromiumInstallCommand(isMacOS: mac);
    return 'Please install Google Chrome (or Microsoft Edge) on this $osName machine so Polyglot\'s Built-in Side-Panel Browser can launch its Chromium engine.\n'
        'Recommended command: $cmd\n'
        'Verify the browser binary is installed and let me know when I can retry in Polyglot Settings → Browser.';
  }

  @override
  State<BrowserSettingsTab> createState() => _BrowserSettingsTabState();
}

final class _BrowserSettingsTabState extends State<BrowserSettingsTab> {
  late final TextEditingController _launchUrlController;
  late final TextEditingController _cdpUrlController;
  String? _statusNotice;
  SettingsTone _statusTone = SettingsTone.accent;
  late Listenable _mergedListenable;

  @override
  void initState() {
    super.initState();
    _mergedListenable = Listenable.merge([
      widget.settingsService,
      widget.browserService,
    ]);
    _launchUrlController = TextEditingController(text: 'https://github.com');
    _cdpUrlController = TextEditingController(
      text: widget.settingsService.settings.cdpEndpointUrl,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!widget.browserService.hasCheckedAvailability) {
        unawaited(widget.browserService.checkAvailability());
      }
      if (!widget.browserService.hasCheckedNpx) {
        unawaited(widget.browserService.checkNpxAvailability());
      }
      if (widget.browserService.installations.isEmpty &&
          !widget.browserService.isDiscoveringProfiles) {
        unawaited(widget.browserService.discoverBrowserInstallations());
      }
    });
  }

  @override
  void didUpdateWidget(covariant BrowserSettingsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settingsService != widget.settingsService ||
        oldWidget.browserService != widget.browserService) {
      _mergedListenable = Listenable.merge([
        widget.settingsService,
        widget.browserService,
      ]);
    }
  }

  @override
  void dispose() {
    _launchUrlController.dispose();
    _cdpUrlController.dispose();
    super.dispose();
  }

  Future<void> _openBrowser() async {
    final raw = _launchUrlController.text.trim();
    final url = raw.startsWith('http://') || raw.startsWith('https://')
        ? raw
        : 'https://${raw.isEmpty ? 'github.com' : raw}';
    final ok = await widget.browserService.openUrl(
      url,
      brightness: Theme.of(context).brightness,
    );
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _statusTone = ok ? SettingsTone.success : SettingsTone.danger;
      _statusNotice = ok
          ? l10n.browserNoticeOpenedUrl(url)
          : (widget.browserService.lastError ?? l10n.browserNoticeOpenFailed);
    });
  }

  Future<void> _syncCookies() async {
    final count = await widget.browserService.syncCookiesFromActiveWindow();
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _statusTone = count > 0 ? SettingsTone.success : SettingsTone.neutral;
      _statusNotice = count > 0
          ? l10n.browserNoticeRefreshedLogins(
              widget.browserService.authenticatedDomains.length,
            )
          : l10n.browserNoticeNoLoginsFound;
    });
  }

  Future<void> _clearSessionData() async {
    await widget.browserService.clearSessionData();
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _statusTone = SettingsTone.neutral;
      _statusNotice = l10n.browserNoticeSignedOutAll;
    });
  }

  Future<void> _copyToolchainCommand(String cmd, String description) async {
    await Clipboard.setData(ClipboardData(text: cmd));
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _statusTone = SettingsTone.accent;
      _statusNotice = l10n.browserNoticeCopiedCmd(description, cmd);
    });
  }

  Future<void> _importProfile(ChromiumProfileInfo profile) async {
    final result = await widget.browserService.importFromProfile(profile);
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      if (result != null) {
        _statusTone = SettingsTone.success;
        _statusNotice = l10n.browserNoticeImportedProfile(
          result.bookmarks.length,
          result.history.length,
          profile.browser.displayName,
          profile.displayName,
        );
      } else {
        _statusTone = SettingsTone.warning;
        _statusNotice =
            widget.browserService.lastError ?? l10n.browserNoticeImportFailed;
      }
    });
  }

  static String _modeLabel(
    AppLocalizations l10n,
    BrowserMcpProvider provider,
  ) => switch (provider) {
    BrowserMcpProvider.builtIn => l10n.browserModeBuiltIn,
    BrowserMcpProvider.playwrightMcp => l10n.browserModePlaywright,
    BrowserMcpProvider.chromeDevToolsMcp => l10n.browserModeDevTools,
  };

  static String _modeOutcomeText({
    required AppLocalizations l10n,
    required BrowserMcpProvider provider,
    required AppSettings settings,
  }) {
    switch (provider) {
      case BrowserMcpProvider.builtIn:
        return l10n.browserOutcomeBuiltIn;
      case BrowserMcpProvider.playwrightMcp:
        if (settings.cdpAttachEnabled) {
          return l10n.browserOutcomePlaywrightExternal;
        }
        return l10n.browserOutcomePlaywrightSide;
      case BrowserMcpProvider.chromeDevToolsMcp:
        if (settings.chromeDevToolsAutoConnect) {
          return l10n.browserOutcomeDevToolsAutoChrome;
        }
        if (settings.cdpAttachEnabled) {
          return l10n.browserOutcomeDevToolsExternal;
        }
        return l10n.browserOutcomeDevToolsSide;
    }
  }

  static String _friendlyBrowserName(
    AppLocalizations l10n,
    String? rawVersion,
  ) {
    if (rawVersion == null || rawVersion.isEmpty) {
      return l10n.browserYourBrowserFallback;
    }
    if (rawVersion.contains('Edg/')) return 'Microsoft Edge';
    if (rawVersion.contains('Chrome/')) return 'Google Chrome';
    return rawVersion;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final browser = widget.browserService;

    return ListenableBuilder(
      listenable: _mergedListenable,
      builder: (context, _) {
        final settings = widget.settingsService.settings;
        final domains = browser.authenticatedDomains;
        final cdpProbe = browser.lastCdpProbe;
        final needsNode =
            settings.browserMcpProvider != BrowserMcpProvider.builtIn &&
            browser.hasCheckedNpx &&
            !browser.isNpxAvailable;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_statusNotice != null) ...[
              SettingsNoticeBanner(
                message: _statusNotice!,
                tone: _statusTone,
                onDismiss: () => setState(() => _statusNotice = null),
              ),
              const SizedBox(height: 14),
            ],

            // 1. Side-Panel Built-in Browser
            SettingsSectionCard(
              eyebrow: l10n.browserSettingsEyebrow,
              title: l10n.browserSettingsTitle,
              description: settings.builtInBrowserEnabled
                  ? l10n.browserSettingsDescOn
                  : l10n.browserSettingsDescOff,
              trailing: SettingsToggleSwitch(
                value: settings.builtInBrowserEnabled,
                onChanged: (v) => unawaited(
                  widget.settingsService.setBuiltInBrowserEnabled(v),
                ),
              ),
              child: !settings.builtInBrowserEnabled
                  ? const SizedBox.shrink()
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SettingsToggleRow(
                          title: l10n.browserOpenLinksTitle,
                          subtitle: settings.openWebLinksInBuiltInBrowser
                              ? l10n.browserOpenLinksSubtitleOn
                              : l10n.browserOpenLinksSubtitleOff,
                          value: settings.openWebLinksInBuiltInBrowser,
                          onChanged: (v) => unawaited(
                            widget.settingsService
                                .setOpenWebLinksInBuiltInBrowser(v),
                          ),
                        ),
                        const SettingsCardDivider(),
                        Text(
                          l10n.browserSignInPrivateSites,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12,
                            weight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: SettingsTextField(
                                controller: _launchUrlController,
                                mono: true,
                                hintText: 'https://github.com',
                                leadingIcon: Icons.public_rounded,
                                onSubmitted: (_) => unawaited(_openBrowser()),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SettingsButton(
                              label: l10n.browserOpenSideBrowser,
                              icon: Icons.open_in_browser_rounded,
                              variant: SettingsButtonVariant.primary,
                              tooltip: l10n.browserOpenSideBrowserTooltip,
                              onTap: () => unawaited(_openBrowser()),
                            ),
                          ],
                        ),
                        if (browser.hasCheckedAvailability &&
                            !browser.isWebviewAvailable) ...[
                          const SizedBox(height: 10),
                          SettingsNoticeBanner(
                            tone: SettingsTone.warning,
                            icon: Icons.warning_amber_rounded,
                            message: l10n.browserNoChromiumWarning,
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              if (widget.onDraftAgentPrompt != null)
                                SettingsButton(
                                  key: const ValueKey<String>(
                                    'ask-agent-install-chromium',
                                  ),
                                  label: l10n.browserAskAgentInstall,
                                  icon: Icons.auto_awesome_rounded,
                                  variant: SettingsButtonVariant.primary,
                                  compact: true,
                                  tooltip:
                                      l10n.browserAskAgentInstallChromeTooltip,
                                  onTap: () => widget.onDraftAgentPrompt!(
                                    BrowserSettingsTab.buildChromiumSetupPrompt(),
                                  ),
                                ),
                              SettingsButton(
                                key: const ValueKey<String>(
                                  'copy-install-chromium',
                                ),
                                label: l10n.browserCopyInstallCommand,
                                icon: PolyglotIcons.copy,
                                variant: SettingsButtonVariant.secondary,
                                compact: true,
                                onTap: () => unawaited(
                                  _copyToolchainCommand(
                                    BrowserSettingsTab.chromiumInstallCommand(),
                                    l10n.browserChromeInstallDesc,
                                  ),
                                ),
                              ),
                              SettingsButton(
                                label: l10n.commonCheckAgain,
                                icon: Icons.refresh_rounded,
                                variant: SettingsButtonVariant.quiet,
                                compact: true,
                                onTap: () =>
                                    unawaited(browser.checkAvailability()),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 12),
                        // Signed-in sites summary box
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: colors.bgCanvas,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: colors.borderSubtle.withValues(alpha: 0.7),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    domains.isNotEmpty
                                        ? Icons.verified_user_outlined
                                        : Icons.lock_open_rounded,
                                    size: 14,
                                    color: domains.isNotEmpty
                                        ? colors.statusOk
                                        : colors.textMuted,
                                  ),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: Text(
                                      domains.isNotEmpty
                                          ? l10n.browserSignedInSitesCount(
                                              domains.length,
                                            )
                                          : l10n.browserNoSignedInSitesYet,
                                      style: PolyglotTypography.uiLabel(
                                        domains.isNotEmpty
                                            ? colors.textPrimary
                                            : colors.textSecondary,
                                        size: 12,
                                        weight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                  if (domains.isNotEmpty)
                                    SettingsStatusBadge(
                                      label: l10n.browserAutoSavedBadge,
                                      tone: SettingsTone.success,
                                      showDot: true,
                                    ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              if (domains.isEmpty)
                                Text(
                                  l10n.browserSignedInSitesHint,
                                  style: PolyglotTypography.uiLabel(
                                    colors.textMuted,
                                    size: 11.5,
                                    weight: FontWeight.w400,
                                  ).copyWith(height: 1.4),
                                )
                              else
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 5,
                                  children: [
                                    for (final host in domains.take(10))
                                      SettingsStatusBadge(
                                        label: host,
                                        tone: SettingsTone.success,
                                      ),
                                    if (domains.length > 10)
                                      SettingsStatusBadge(
                                        label: l10n.browserMoreDomainsBadge(
                                          domains.length - 10,
                                        ),
                                      ),
                                  ],
                                ),
                              const SizedBox(height: 9),
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                children: [
                                  SettingsButton(
                                    label: l10n.browserRefreshLogins,
                                    icon: Icons.sync_rounded,
                                    variant: SettingsButtonVariant.secondary,
                                    compact: true,
                                    tooltip: l10n.browserRefreshLoginsTooltip,
                                    onTap: () => unawaited(_syncCookies()),
                                  ),
                                  SettingsButton(
                                    label: l10n.browserSignOutClear,
                                    icon: Icons.delete_outline_rounded,
                                    variant: SettingsButtonVariant.quiet,
                                    compact: true,
                                    tooltip: l10n.browserSignOutClearTooltip,
                                    onTap: () => unawaited(_clearSessionData()),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
            ),

            const SizedBox(height: 16),

            // 2. AI Web Browsing
            SettingsSectionCard(
              eyebrow: l10n.browserAiEyebrow,
              title: l10n.browserAiTitle,
              description: settings.browserMcpEnabled
                  ? l10n.browserAiDescOn
                  : l10n.browserAiDescOff,
              trailing: SettingsToggleSwitch(
                value: settings.browserMcpEnabled,
                onChanged: (v) =>
                    unawaited(widget.settingsService.setBrowserMcpEnabled(v)),
              ),
              child: !settings.browserMcpEnabled
                  ? const SizedBox.shrink()
                  : Column(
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
                                    l10n.browserModeHeading,
                                    style: PolyglotTypography.uiLabel(
                                      colors.textPrimary,
                                      size: 12.5,
                                      weight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    l10n.browserModeEffectNote,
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
                            SettingsSegmentedControl<BrowserMcpProvider>(
                              value: settings.browserMcpProvider,
                              items: [
                                for (final p in BrowserMcpProvider.values)
                                  (p, _modeLabel(l10n, p)),
                              ],
                              onChanged: (p) => unawaited(
                                widget.settingsService.setBrowserMcpProvider(p),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        SettingsNoticeBanner(
                          tone: SettingsTone.neutral,
                          icon: switch (settings.browserMcpProvider) {
                            BrowserMcpProvider.builtIn =>
                              Icons.web_asset_rounded,
                            BrowserMcpProvider.playwrightMcp =>
                              Icons.auto_fix_high_rounded,
                            BrowserMcpProvider.chromeDevToolsMcp =>
                              Icons.developer_mode_rounded,
                          },
                          message: _modeOutcomeText(
                            l10n: l10n,
                            provider: settings.browserMcpProvider,
                            settings: settings,
                          ),
                        ),
                        if (needsNode) ...[
                          const SizedBox(height: 10),
                          SettingsNoticeBanner(
                            tone: SettingsTone.warning,
                            icon: Icons.warning_amber_rounded,
                            message: l10n.browserNodeMissingWarning(
                              _modeLabel(l10n, settings.browserMcpProvider),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              if (widget.onDraftAgentPrompt != null)
                                SettingsButton(
                                  key: const ValueKey<String>(
                                    'ask-agent-install-node',
                                  ),
                                  label: l10n.browserAskAgentSetup,
                                  icon: Icons.auto_awesome_rounded,
                                  variant: SettingsButtonVariant.primary,
                                  compact: true,
                                  tooltip: l10n.browserAskAgentSetupNodeTooltip(
                                    _modeLabel(
                                      l10n,
                                      settings.browserMcpProvider,
                                    ),
                                  ),
                                  onTap: () => widget.onDraftAgentPrompt!(
                                    BrowserSettingsTab.buildBrowserToolchainSetupPrompt(
                                      provider: settings.browserMcpProvider,
                                      needsNode: true,
                                    ),
                                  ),
                                ),
                              SettingsButton(
                                key: const ValueKey<String>(
                                  'copy-install-node',
                                ),
                                label: l10n.browserCopyInstallCommand,
                                icon: PolyglotIcons.copy,
                                variant: SettingsButtonVariant.secondary,
                                compact: true,
                                onTap: () => unawaited(
                                  _copyToolchainCommand(
                                    BrowserSettingsTab.nodeInstallCommand(),
                                    l10n.browserNodeInstallDesc,
                                  ),
                                ),
                              ),
                              SettingsButton(
                                label: l10n.commonCheckAgain,
                                icon: Icons.refresh_rounded,
                                variant: SettingsButtonVariant.quiet,
                                compact: true,
                                onTap: () =>
                                    unawaited(browser.checkNpxAvailability()),
                              ),
                            ],
                          ),
                        ] else if (settings.browserMcpProvider !=
                            BrowserMcpProvider.builtIn) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              if (widget.onDraftAgentPrompt != null)
                                SettingsButton(
                                  key: ValueKey<String>(
                                    'ask-agent-setup-${settings.browserMcpProvider.name}',
                                  ),
                                  label: l10n.browserAskAgentSetupMode(
                                    _modeLabel(
                                      l10n,
                                      settings.browserMcpProvider,
                                    ),
                                  ),
                                  icon: Icons.auto_awesome_rounded,
                                  variant: SettingsButtonVariant.secondary,
                                  compact: true,
                                  tooltip: l10n.browserAskAgentSetupModeTooltip(
                                    _modeLabel(
                                      l10n,
                                      settings.browserMcpProvider,
                                    ),
                                  ),
                                  onTap: () => widget.onDraftAgentPrompt!(
                                    BrowserSettingsTab.buildBrowserToolchainSetupPrompt(
                                      provider: settings.browserMcpProvider,
                                      needsNode: false,
                                    ),
                                  ),
                                ),
                              SettingsButton(
                                key: ValueKey<String>(
                                  'copy-setup-${settings.browserMcpProvider.name}',
                                ),
                                label: l10n.browserCopySetupCommand,
                                icon: PolyglotIcons.copy,
                                variant: SettingsButtonVariant.quiet,
                                compact: true,
                                onTap: () => unawaited(
                                  _copyToolchainCommand(
                                    BrowserSettingsTab.mcpToolchainCommand(
                                      settings.browserMcpProvider,
                                    ),
                                    l10n.browserModeSetupDesc(
                                      _modeLabel(
                                        l10n,
                                        settings.browserMcpProvider,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (settings.browserMcpProvider ==
                            BrowserMcpProvider.chromeDevToolsMcp) ...[
                          const SettingsCardDivider(),
                          SettingsToggleRow(
                            title: l10n.browserConnectOpenChromeTitle,
                            subtitle: settings.chromeDevToolsAutoConnect
                                ? l10n.browserConnectOpenChromeSubtitleOn
                                : l10n.browserConnectOpenChromeSubtitleOff,
                            value: settings.chromeDevToolsAutoConnect,
                            onChanged: (v) => unawaited(
                              widget.settingsService
                                  .setChromeDevToolsAutoConnect(v),
                            ),
                          ),
                        ],
                      ],
                    ),
            ),

            const SizedBox(height: 16),

            // 3. Desktop Browser Integration (Bookmarks + Reuse Existing Logins)
            SettingsSectionCard(
              eyebrow: l10n.browserDesktopEyebrow,
              title: l10n.browserDesktopTitle,
              description: l10n.browserDesktopDesc,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Part A: Bookmarks & History suggestions
                  SettingsToggleRow(
                    title: l10n.browserSuggestBookmarksTitle,
                    subtitle: settings.browserImportConsentGranted
                        ? l10n.browserSuggestBookmarksSubtitleOn
                        : l10n.browserSuggestBookmarksSubtitleOff,
                    value: settings.browserImportConsentGranted,
                    onChanged: (v) async {
                      if (v) {
                        await widget.settingsService
                            .setBrowserImportConsentGranted(true);
                      } else {
                        await browser.revokeConsentAndClearImports();
                      }
                    },
                  ),
                  if (settings.browserImportConsentGranted) ...[
                    const SizedBox(height: 10),
                    if (browser.lastImport != null) ...[
                      SettingsNoticeBanner(
                        tone: SettingsTone.success,
                        icon: PolyglotIcons.check,
                        message: l10n.browserBookmarksReadySummary(
                          browser.importedBookmarks.length,
                          browser.importedBookmarks.length == 1
                              ? l10n.browserBookmarkWordOne
                              : l10n.browserBookmarkWordMany,
                          browser.importedHistory.length,
                          browser.importedHistory.length == 1
                              ? l10n.browserHistoryWordOne
                              : l10n.browserHistoryWordMany,
                          browser.lastImport!.profile.browser.displayName,
                          browser.lastImport!.profile.displayName,
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.browserBookmarksPrivacyNote,
                            style: PolyglotTypography.uiLabel(
                              colors.textMuted,
                              size: 11,
                              weight: FontWeight.w400,
                            ).copyWith(height: 1.35),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SettingsButton(
                          label: browser.isDiscoveringProfiles
                              ? l10n.commonScanning
                              : l10n.commonRefresh,
                          icon: Icons.refresh_rounded,
                          variant: SettingsButtonVariant.secondary,
                          compact: true,
                          loading: browser.isDiscoveringProfiles,
                          onTap: browser.isDiscoveringProfiles
                              ? null
                              : () => unawaited(
                                  browser.discoverBrowserInstallations(),
                                ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (browser.installations.isEmpty)
                      Text(
                        l10n.browserNoProfilesFound,
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 11.5,
                          weight: FontWeight.w400,
                        ),
                      )
                    else
                      for (
                        var idx = 0;
                        idx < browser.installations.length;
                        idx++
                      )
                        _buildInstallationGroup(
                          colors: colors,
                          l10n: l10n,
                          installation: browser.installations[idx],
                          browser: browser,
                          isLast: idx == browser.installations.length - 1,
                        ),
                  ],

                  const SettingsCardDivider(),

                  // Part B: Reuse logins from an open Edge or Chrome window
                  SettingsToggleRow(
                    title: l10n.browserReuseLoginsTitle,
                    subtitle: settings.cdpAttachEnabled
                        ? l10n.browserReuseLoginsSubtitleOn
                        : l10n.browserReuseLoginsSubtitleOff,
                    value: settings.cdpAttachEnabled,
                    onChanged: (v) => unawaited(
                      widget.settingsService.setCdpAttachEnabled(v),
                    ),
                  ),
                  if (settings.cdpAttachEnabled) ...[
                    const SizedBox(height: 10),
                    Text(
                      l10n.browserCdpStep1,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 11.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        SettingsButton(
                          label: l10n.browserOpenConnectableEdge,
                          icon: Icons.launch_rounded,
                          variant: SettingsButtonVariant.secondary,
                          compact: true,
                          tooltip: l10n.browserOpenConnectableEdgeTooltip,
                          onTap: () => unawaited(
                            browser.launchDebugBrowserProfile(
                              ChromiumBrowserKind.edge,
                            ),
                          ),
                        ),
                        SettingsButton(
                          label: l10n.browserOpenConnectableChrome,
                          icon: Icons.launch_rounded,
                          variant: SettingsButtonVariant.secondary,
                          compact: true,
                          tooltip: l10n.browserOpenConnectableChromeTooltip,
                          onTap: () => unawaited(
                            browser.launchDebugBrowserProfile(
                              ChromiumBrowserKind.chrome,
                            ),
                          ),
                        ),
                        SettingsButton(
                          label: l10n.browserCopyChromeSetupLink,
                          icon: PolyglotIcons.copy,
                          variant: SettingsButtonVariant.quiet,
                          compact: true,
                          tooltip: l10n.browserCopyChromeSetupLinkTooltip,
                          onTap: () async {
                            await Clipboard.setData(
                              const ClipboardData(
                                text: 'chrome://inspect/#remote-debugging',
                              ),
                            );
                            if (!mounted) return;
                            setState(() {
                              _statusTone = SettingsTone.accent;
                              _statusNotice =
                                  l10n.browserCopiedChromeSetupLinkNotice;
                            });
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      l10n.browserCdpStep2,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 11.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: SettingsTextField(
                            controller: _cdpUrlController,
                            mono: true,
                            leadingIcon: Icons.link_rounded,
                            hintText: 'http://127.0.0.1:9222',
                            onSubmitted: (v) => unawaited(
                              widget.settingsService.setCdpEndpointUrl(v),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SettingsButton(
                          label: browser.isProbingCdp
                              ? l10n.commonChecking
                              : l10n.browserCheckConnection,
                          icon: Icons.bolt_rounded,
                          variant: SettingsButtonVariant.primary,
                          loading: browser.isProbingCdp,
                          onTap: browser.isProbingCdp
                              ? null
                              : () async {
                                  await widget.settingsService
                                      .setCdpEndpointUrl(
                                        _cdpUrlController.text,
                                      );
                                  await browser.probeCdpEndpoint(
                                    endpointOverride: _cdpUrlController.text,
                                  );
                                },
                        ),
                      ],
                    ),
                    if (cdpProbe != null) ...[
                      const SizedBox(height: 10),
                      SettingsNoticeBanner(
                        tone: cdpProbe.connected
                            ? SettingsTone.success
                            : SettingsTone.warning,
                        message: cdpProbe.connected
                            ? (cdpProbe.pages.length == 1
                                  ? l10n.browserConnectedNoticeOne(
                                      _friendlyBrowserName(
                                        l10n,
                                        cdpProbe.browserVersion,
                                      ),
                                      cdpProbe.pages.length,
                                    )
                                  : l10n.browserConnectedNoticeMany(
                                      _friendlyBrowserName(
                                        l10n,
                                        cdpProbe.browserVersion,
                                      ),
                                      cdpProbe.pages.length,
                                    ))
                            : l10n.browserNotConnectedNotice,
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildInstallationGroup({
    required PolyglotColors colors,
    required AppLocalizations l10n,
    required ChromiumBrowserInstallation installation,
    required BuiltInBrowserService browser,
    required bool isLast,
  }) {
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            installation.browser.displayName,
            style: PolyglotTypography.uiLabel(
              colors.textPrimary,
              size: 12,
              weight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          if (installation.profiles.isEmpty && installation.accessDenied)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
              decoration: BoxDecoration(
                color: colors.bgCanvas,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: colors.statusDanger.withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(
                    Icons.lock_outline_rounded,
                    size: 15,
                    color: colors.statusDanger,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      Platform.isMacOS
                          ? l10n.browserMacAccessDenied(
                              installation.browser.displayName,
                            )
                          : l10n.browserGenericAccessDenied(
                              installation.browser.displayName,
                            ),
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 11,
                        weight: FontWeight.w400,
                      ).copyWith(height: 1.35),
                    ),
                  ),
                  if (Platform.isMacOS) ...[
                    const SizedBox(width: 10),
                    SettingsButton(
                      label: l10n.browserOpenFullDiskAccess,
                      icon: Icons.arrow_forward_rounded,
                      variant: SettingsButtonVariant.primary,
                      compact: true,
                      onTap: () => unawaited(
                        Process.start('/usr/bin/open', const <String>[
                          'x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles',
                        ], mode: ProcessStartMode.detached),
                      ),
                    ),
                  ],
                ],
              ),
            )
          else if (installation.profiles.isEmpty)
            Text(
              l10n.browserInstalledNoProfiles,
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 11,
                weight: FontWeight.w400,
              ),
            )
          else
            for (final prof in installation.profiles.take(4))
              Container(
                margin: const EdgeInsets.only(bottom: 6),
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
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            prof.userEmail != null
                                ? '${prof.displayName} · ${prof.userEmail}'
                                : prof.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 12,
                              weight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${prof.hasBookmarks ? l10n.browserBookmarksReady : l10n.browserNoBookmarks} · '
                            '${prof.hasHistory ? l10n.browserRecentSitesReady : l10n.browserNoHistory}',
                            style: PolyglotTypography.uiLabel(
                              colors.textMuted,
                              size: 10.5,
                              weight: FontWeight.w400,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    SettingsButton(
                      label: browser.isImporting
                          ? l10n.commonImporting
                          : l10n.commonImport,
                      icon: Icons.download_rounded,
                      variant: SettingsButtonVariant.primary,
                      compact: true,
                      loading: browser.isImporting,
                      tooltip: l10n.browserImportProfileTooltip(
                        prof.displayName,
                      ),
                      onTap: !browser.isImporting
                          ? () => unawaited(_importProfile(prof))
                          : null,
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}
