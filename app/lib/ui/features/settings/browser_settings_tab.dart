import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/chromium_profile_importer.dart';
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
    setState(() {
      _statusTone = ok ? SettingsTone.success : SettingsTone.danger;
      _statusNotice = ok
          ? 'Opened $url in Polyglot\'s side-panel browser. Sign in there and your private link previews will unlock automatically.'
          : (widget.browserService.lastError ??
                'Could not open the side-panel browser.');
    });
  }

  Future<void> _syncCookies() async {
    final count = await widget.browserService.syncCookiesFromActiveWindow();
    if (!mounted) return;
    setState(() {
      _statusTone = count > 0 ? SettingsTone.success : SettingsTone.neutral;
      _statusNotice = count > 0
          ? 'Updated logins for ${widget.browserService.authenticatedDomains.length} signed-in sites.'
          : 'No signed-in sites found yet — open a site above and sign in first.';
    });
  }

  Future<void> _clearSessionData() async {
    await widget.browserService.clearSessionData();
    if (!mounted) return;
    setState(() {
      _statusTone = SettingsTone.neutral;
      _statusNotice =
          'Signed out of all sites and cleared saved side-panel browser data.';
    });
  }

  Future<void> _copyToolchainCommand(String cmd, String description) async {
    await Clipboard.setData(ClipboardData(text: cmd));
    if (!mounted) return;
    setState(() {
      _statusTone = SettingsTone.accent;
      _statusNotice =
          'Copied $description to your clipboard. Paste and run it in a terminal: $cmd';
    });
  }

  Future<void> _importProfile(ChromiumProfileInfo profile) async {
    final result = await widget.browserService.importFromProfile(profile);
    if (!mounted) return;
    setState(() {
      if (result != null) {
        _statusTone = SettingsTone.success;
        _statusNotice =
            'Added ${result.bookmarks.length} bookmarks and ${result.history.length} recent pages from ${profile.browser.displayName} (${profile.displayName}) to your address bar suggestions.';
      } else {
        _statusTone = SettingsTone.warning;
        _statusNotice =
            widget.browserService.lastError ?? 'Could not import profile data.';
      }
    });
  }

  static String _modeLabel(BrowserMcpProvider provider) => switch (provider) {
    BrowserMcpProvider.builtIn => 'Built-in',
    BrowserMcpProvider.playwrightMcp => 'Playwright',
    BrowserMcpProvider.chromeDevToolsMcp => 'DevTools',
  };

  static String _modeOutcomeText({
    required BrowserMcpProvider provider,
    required AppSettings settings,
  }) {
    switch (provider) {
      case BrowserMcpProvider.builtIn:
        return 'AI opens and controls Polyglot\'s side-panel browser directly. Works out of the box with zero setup — great for reading pages, clicking, and typing.';
      case BrowserMcpProvider.playwrightMcp:
        if (settings.cdpAttachEnabled) {
          return 'AI controls your linked Edge or Chrome window using Playwright across tabs, keeping all of your existing website logins.';
        }
        return 'AI opens Polyglot\'s multi-tab side-panel browser automatically and uses Playwright for reliable form-filling, multi-tab workflows, and screenshots.';
      case BrowserMcpProvider.chromeDevToolsMcp:
        if (settings.chromeDevToolsAutoConnect) {
          return 'AI connects directly to your open Chrome window to inspect console logs, network activity, and screenshots — keeping your active logins.';
        }
        if (settings.cdpAttachEnabled) {
          return 'AI inspects your linked Edge or Chrome window with full developer tools, console logs, and network details.';
        }
        return 'AI opens Polyglot\'s multi-tab side-panel browser automatically with full developer tools — console logs, network activity, and screenshots.';
    }
  }

  static String _friendlyBrowserName(String? rawVersion) {
    if (rawVersion == null || rawVersion.isEmpty) return 'your browser';
    if (rawVersion.contains('Edg/')) return 'Microsoft Edge';
    if (rawVersion.contains('Chrome/')) return 'Google Chrome';
    return rawVersion;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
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
              eyebrow: 'BUILT-IN BROWSER',
              title: 'Polyglot Desktop Browser',
              description: settings.builtInBrowserEnabled
                  ? 'Browse and sign in right inside Polyglot\'s side panel. Your logins automatically unlock private link previews and AI web tasks.'
                  : 'Side-panel browser is turned off. Turn this on to browse inside Polyglot and unlock private link previews.',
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
                          title: 'Open web links inside Polyglot',
                          subtitle: settings.openWebLinksInBuiltInBrowser
                              ? 'Clicking a web link or preview chip opens it inside Polyglot\'s side panel.'
                              : 'Clicking a web link or preview chip opens it in your default desktop browser.',
                          value: settings.openWebLinksInBuiltInBrowser,
                          onChanged: (v) => unawaited(
                            widget.settingsService
                                .setOpenWebLinksInBuiltInBrowser(v),
                          ),
                        ),
                        const SettingsCardDivider(),
                        Text(
                          'Sign in to private sites',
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
                              label: 'Open Side Browser',
                              icon: Icons.open_in_browser_rounded,
                              variant: SettingsButtonVariant.primary,
                              tooltip:
                                  'Opens this page inside Polyglot\'s side-panel Browser tab',
                              onTap: () => unawaited(_openBrowser()),
                            ),
                          ],
                        ),
                        if (browser.hasCheckedAvailability &&
                            !browser.isWebviewAvailable) ...[
                          const SizedBox(height: 10),
                          const SettingsNoticeBanner(
                            tone: SettingsTone.warning,
                            icon: Icons.warning_amber_rounded,
                            message:
                                'No Chromium browser (Chrome or Edge) was detected for the side-panel browser. Install Chrome or Edge to unlock Built-in Browser.',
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
                                  label: 'Ask Agent to Install',
                                  icon: Icons.auto_awesome_rounded,
                                  variant: SettingsButtonVariant.primary,
                                  compact: true,
                                  tooltip:
                                      'Pre-fills your chat input so your agent installs Chrome in one Enter',
                                  onTap: () => widget.onDraftAgentPrompt!(
                                    BrowserSettingsTab.buildChromiumSetupPrompt(),
                                  ),
                                ),
                              SettingsButton(
                                key: const ValueKey<String>(
                                  'copy-install-chromium',
                                ),
                                label: 'Copy Install Command',
                                icon: PolyglotIcons.copy,
                                variant: SettingsButtonVariant.secondary,
                                compact: true,
                                onTap: () => unawaited(
                                  _copyToolchainCommand(
                                    BrowserSettingsTab.chromiumInstallCommand(),
                                    'Chrome install command',
                                  ),
                                ),
                              ),
                              SettingsButton(
                                label: 'Check Again',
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
                                          ? 'Signed-in sites (${domains.length})'
                                          : 'No signed-in sites yet',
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
                                    const SettingsStatusBadge(
                                      label: 'AUTO-SAVED',
                                      tone: SettingsTone.success,
                                      showDot: true,
                                    ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              if (domains.isEmpty)
                                Text(
                                  'Open GitHub, Linear, or Notion above and sign in once — Polyglot remembers your login automatically so private link previews load right in chat.',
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
                                        label: '+${domains.length - 10} MORE',
                                      ),
                                  ],
                                ),
                              const SizedBox(height: 9),
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                children: [
                                  SettingsButton(
                                    label: 'Refresh Logins',
                                    icon: Icons.sync_rounded,
                                    variant: SettingsButtonVariant.secondary,
                                    compact: true,
                                    tooltip:
                                        'Checks your open browser now to pick up any fresh sign-ins',
                                    onTap: () => unawaited(_syncCookies()),
                                  ),
                                  SettingsButton(
                                    label: 'Sign Out & Clear',
                                    icon: Icons.delete_outline_rounded,
                                    variant: SettingsButtonVariant.quiet,
                                    compact: true,
                                    tooltip:
                                        'Clears all saved logins and browsing data from Polyglot\'s side browser',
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
              eyebrow: 'AI BROWSING',
              title: 'Let AI Browse the Web',
              description: settings.browserMcpEnabled
                  ? 'Allow AI assistants in your chats to open web pages, read live content, fill forms, and take screenshots for you.'
                  : 'AI assistants cannot open or interact with web pages. Turn this on to allow web tasks in chat.',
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
                                    'Browsing Mode',
                                    style: PolyglotTypography.uiLabel(
                                      colors.textPrimary,
                                      size: 12.5,
                                      weight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Takes effect when starting a new chat session.',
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
                                  (p, _modeLabel(p)),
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
                            provider: settings.browserMcpProvider,
                            settings: settings,
                          ),
                        ),
                        if (needsNode) ...[
                          const SizedBox(height: 10),
                          SettingsNoticeBanner(
                            tone: SettingsTone.warning,
                            icon: Icons.warning_amber_rounded,
                            message:
                                'Node.js is needed for ${_modeLabel(settings.browserMcpProvider)} mode. Let your agent install it in one Enter, copy the install command, or switch to Built-in.',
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
                                  label: 'Ask Agent to Set Up',
                                  icon: Icons.auto_awesome_rounded,
                                  variant: SettingsButtonVariant.primary,
                                  compact: true,
                                  tooltip:
                                      'Pre-fills your chat input so your agent installs Node.js and ${_modeLabel(settings.browserMcpProvider)} in one Enter',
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
                                label: 'Copy Install Command',
                                icon: PolyglotIcons.copy,
                                variant: SettingsButtonVariant.secondary,
                                compact: true,
                                onTap: () => unawaited(
                                  _copyToolchainCommand(
                                    BrowserSettingsTab.nodeInstallCommand(),
                                    'Node.js install command',
                                  ),
                                ),
                              ),
                              SettingsButton(
                                label: 'Check Again',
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
                                  label:
                                      'Ask Agent to Set Up ${_modeLabel(settings.browserMcpProvider)}',
                                  icon: Icons.auto_awesome_rounded,
                                  variant: SettingsButtonVariant.secondary,
                                  compact: true,
                                  tooltip:
                                      'Pre-fills your chat input to pre-install & verify ${_modeLabel(settings.browserMcpProvider)} in one Enter',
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
                                label: 'Copy Setup Command',
                                icon: PolyglotIcons.copy,
                                variant: SettingsButtonVariant.quiet,
                                compact: true,
                                onTap: () => unawaited(
                                  _copyToolchainCommand(
                                    BrowserSettingsTab.mcpToolchainCommand(
                                      settings.browserMcpProvider,
                                    ),
                                    '${_modeLabel(settings.browserMcpProvider)} setup command',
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
                            title: 'Connect directly to my open Chrome',
                            subtitle: settings.chromeDevToolsAutoConnect
                                ? 'AI uses your open Chrome tabs and existing logins without signing in again (Chrome 144+ with remote debugging enabled).'
                                : 'AI uses Polyglot\'s side-panel browser (or the linked browser below) instead.',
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
              eyebrow: 'YOUR DESKTOP BROWSER',
              title: 'Edge & Chrome Integration',
              description:
                  'Optionally bring your bookmarks into Polyglot\'s address bar or let Polyglot share logins from an already signed-in Edge or Chrome window.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Part A: Bookmarks & History suggestions
                  SettingsToggleRow(
                    title: 'Suggest Edge or Chrome bookmarks in address bar',
                    subtitle: settings.browserImportConsentGranted
                        ? 'Imported bookmarks and recent sites appear as autocomplete suggestions. Turning this off removes them immediately.'
                        : 'Polyglot never reads your Edge or Chrome profile unless you turn this on.',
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
                        message:
                            '${browser.importedBookmarks.length} ${browser.importedBookmarks.length == 1 ? 'bookmark' : 'bookmarks'} and ${browser.importedHistory.length} ${browser.importedHistory.length == 1 ? 'recent page' : 'recent pages'} ready from ${browser.lastImport!.profile.browser.displayName} (${browser.lastImport!.profile.displayName}).',
                      ),
                      const SizedBox(height: 10),
                    ],
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Only bookmarks and recent page titles are imported — your browser passwords and logins stay private.',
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
                              ? 'Scanning…'
                              : 'Refresh',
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
                        'No Microsoft Edge or Google Chrome profiles were found on this computer.',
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
                          installation: browser.installations[idx],
                          browser: browser,
                          isLast: idx == browser.installations.length - 1,
                        ),
                  ],

                  const SettingsCardDivider(),

                  // Part B: Reuse logins from an open Edge or Chrome window
                  SettingsToggleRow(
                    title: 'Reuse logins from an open Edge or Chrome window',
                    subtitle: settings.cdpAttachEnabled
                        ? 'Private link previews and AI browsing use the websites you\'re signed into in that Edge or Chrome window.'
                        : 'Polyglot uses its own side-panel browser instead of connecting to an external browser.',
                    value: settings.cdpAttachEnabled,
                    onChanged: (v) => unawaited(
                      widget.settingsService.setCdpAttachEnabled(v),
                    ),
                  ),
                  if (settings.cdpAttachEnabled) ...[
                    const SizedBox(height: 10),
                    Text(
                      '1. Open a connectable browser window (or turn on Remote Debugging in Chrome):',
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
                          label: 'Open Connectable Edge',
                          icon: Icons.launch_rounded,
                          variant: SettingsButtonVariant.secondary,
                          compact: true,
                          tooltip:
                              'Launches a dedicated Edge window that Polyglot can safely share logins with',
                          onTap: () => unawaited(
                            browser.launchDebugBrowserProfile(
                              ChromiumBrowserKind.edge,
                            ),
                          ),
                        ),
                        SettingsButton(
                          label: 'Open Connectable Chrome',
                          icon: Icons.launch_rounded,
                          variant: SettingsButtonVariant.secondary,
                          compact: true,
                          tooltip:
                              'Launches a dedicated Chrome window that Polyglot can safely share logins with',
                          onTap: () => unawaited(
                            browser.launchDebugBrowserProfile(
                              ChromiumBrowserKind.chrome,
                            ),
                          ),
                        ),
                        SettingsButton(
                          label: 'Copy Chrome Setup Link',
                          icon: PolyglotIcons.copy,
                          variant: SettingsButtonVariant.quiet,
                          compact: true,
                          tooltip:
                              'Copies chrome://inspect/#remote-debugging to paste into Chrome\'s address bar',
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
                                  'Copied setup link — paste it into Chrome\'s address bar and toggle Remote Debugging on.';
                            });
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '2. Verify connection:',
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
                              ? 'Checking…'
                              : 'Check Connection',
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
                            ? 'Connected to ${_friendlyBrowserName(cdpProbe.browserVersion)} (${cdpProbe.pages.length} open ${cdpProbe.pages.length == 1 ? 'tab' : 'tabs'}).'
                            : 'No connectable browser detected yet. Click Open Connectable Edge/Chrome above, then try Check Connection again.',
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
                          ? 'macOS blocked reading ${installation.browser.displayName} profiles (Operation not permitted). Add /Applications/polyglot.app in System Settings → Privacy & Security → Full Disk Access (click "+" if not listed), reopen Polyglot, then click Refresh.'
                          : 'Permission denied when reading ${installation.browser.displayName} profiles.',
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
                      label: 'Open Full Disk Access',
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
              'Installed, but no user profiles were found.',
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
                            '${prof.hasBookmarks ? 'Bookmarks ready' : 'No bookmarks'} · '
                            '${prof.hasHistory ? 'Recent sites ready' : 'No history'}',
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
                      label: browser.isImporting ? 'Importing…' : 'Import',
                      icon: Icons.download_rounded,
                      variant: SettingsButtonVariant.primary,
                      compact: true,
                      loading: browser.isImporting,
                      tooltip:
                          'Add bookmarks and recent sites from ${prof.displayName} to Polyglot\'s address bar',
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
