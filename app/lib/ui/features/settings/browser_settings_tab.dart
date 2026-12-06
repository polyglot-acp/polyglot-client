import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/chromium_profile_importer.dart';
import '../../../services/app_settings.dart';
import '../../../services/built_in_browser_service.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import 'settings_primitives.dart';

/// Settings tab for Polyglot's Built-in Desktop Browser (`M4-J`), consented
/// Microsoft Edge & Google Chrome profile/bookmarks/history import, and
/// sanctioned live auth reuse via localhost CDP.
final class BrowserSettingsTab extends StatefulWidget {
  const BrowserSettingsTab({
    super.key,
    required this.settingsService,
    required this.browserService,
  });

  final SettingsService settingsService;
  final BuiltInBrowserService browserService;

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
          ? 'Opened $url in Polyglot Built-in Browser. Sign in, then click Sync Cookies so Website Chips can reuse that login.'
          : (widget.browserService.lastError ??
                'Could not open the built-in browser.');
    });
  }

  Future<void> _syncCookies() async {
    final count = await widget.browserService.syncCookiesFromActiveWindow();
    if (!mounted) return;
    setState(() {
      _statusTone = count > 0 ? SettingsTone.success : SettingsTone.neutral;
      _statusNotice = count > 0
          ? 'Synced $count scoped session cookies across ${widget.browserService.authenticatedDomains.length} signed-in domains.'
          : 'No new cookies found yet — open a site in the Built-in Browser and sign in first.';
    });
  }

  Future<void> _clearSessionData() async {
    await widget.browserService.clearSessionData();
    if (!mounted) return;
    setState(() {
      _statusTone = SettingsTone.neutral;
      _statusNotice =
          'Cleared Polyglot Built-in Browser cookies and cached session storage.';
    });
  }

  Future<void> _importProfile(ChromiumProfileInfo profile) async {
    final result = await widget.browserService.importFromProfile(profile);
    if (!mounted) return;
    setState(() {
      if (result != null) {
        _statusTone = SettingsTone.success;
        _statusNotice =
            'Imported ${result.bookmarks.length} bookmarks and ${result.history.length} history entries from ${profile.browser.displayName} (${profile.displayName}).';
      } else {
        _statusTone = SettingsTone.warning;
        _statusNotice =
            widget.browserService.lastError ?? 'Profile import was skipped.';
      }
    });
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

            // 1. Built-in Browser & Authenticated Sessions
            SettingsSectionCard(
              eyebrow: 'BUILT-IN BROWSER',
              title: 'Polyglot Desktop Browser',
              description:
                  'Sign in once inside Polyglot (WebView2 on Windows / WKWebView on macOS) so Website Chips can preview private PRs, issues, and pages automatically.',
              trailing: SettingsToggleSwitch(
                value: settings.builtInBrowserEnabled,
                onChanged: (v) => unawaited(
                  widget.settingsService.setBuiltInBrowserEnabled(v),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SettingsToggleRow(
                    title: 'Open external web links in Built-in Browser',
                    subtitle:
                        'Applies when Ctrl/⌘+Clicking a chip or opening a link directly. Off opens your system default browser.',
                    value: settings.openWebLinksInBuiltInBrowser,
                    onChanged: (v) => unawaited(
                      widget.settingsService.setOpenWebLinksInBuiltInBrowser(v),
                    ),
                  ),
                  const SettingsCardDivider(),
                  SettingsToggleRow(
                    title: 'Allow ACP agents to use Browser tools',
                    subtitle:
                        'Exposes local navigation and consented history lookup to agents via Polyglot\'s loopback Browser MCP server.',
                    value: settings.browserMcpEnabled,
                    onChanged: (v) => unawaited(
                      widget.settingsService.setBrowserMcpEnabled(v),
                    ),
                  ),
                  const SettingsCardDivider(),
                  Text(
                    'Quick launch & session sync',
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
                        label: 'Open Browser',
                        icon: Icons.open_in_browser_rounded,
                        variant: SettingsButtonVariant.primary,
                        tooltip: settings.builtInBrowserEnabled
                            ? 'Open URL in Polyglot Built-in Browser'
                            : 'Enable Polyglot Desktop Browser above first',
                        onTap: settings.builtInBrowserEnabled
                            ? () => unawaited(_openBrowser())
                            : null,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      SettingsButton(
                        label: 'Sync Cookies',
                        icon: Icons.sync_rounded,
                        variant: SettingsButtonVariant.secondary,
                        tooltip:
                            'Import active logins from the open Built-in Browser window into Polyglot\'s scoped chip cache',
                        onTap: () => unawaited(_syncCookies()),
                      ),
                      SettingsButton(
                        label: 'Clear Sessions',
                        icon: Icons.delete_outline_rounded,
                        variant: SettingsButtonVariant.quiet,
                        onTap: () => unawaited(_clearSessionData()),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  // Signed-in session summary box
                  Container(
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
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              domains.isNotEmpty
                                  ? Icons.verified_user_outlined
                                  : Icons.cookie_outlined,
                              size: 14,
                              color: domains.isNotEmpty
                                  ? colors.statusOk
                                  : colors.textMuted,
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                domains.isNotEmpty
                                    ? 'Signed-in chip sessions (${domains.length} domains · ${browser.totalCookieCount} cookies)'
                                    : 'No signed-in sites yet',
                                style: PolyglotTypography.uiLabel(
                                  domains.isNotEmpty
                                      ? colors.textPrimary
                                      : colors.textSecondary,
                                  size: 11.5,
                                  weight: FontWeight.w500,
                                ),
                              ),
                            ),
                            if (domains.isNotEmpty)
                              const SettingsStatusBadge(
                                label: 'READY',
                                tone: SettingsTone.success,
                                showDot: true,
                              ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        if (domains.isEmpty)
                          Text(
                            'Step 1: Click Open Browser above and sign into GitHub, Linear, or Notion. Step 2: Click Sync Cookies to enable authenticated inline chip cards.',
                            style: PolyglotTypography.uiLabel(
                              colors.textMuted,
                              size: 11,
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
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // 2. Consented Edge & Chrome Bookmarks / History Import
            SettingsSectionCard(
              eyebrow: 'PROFILE IMPORT',
              title: 'Edge & Chrome Bookmarks and History',
              description:
                  'Optionally bring your bookmarks and recent pages into Polyglot. Modern Windows Edge and Chrome lock cookies on disk with App-Bound Encryption, so raw disk cookies are never touched.',
              trailing: SettingsButton(
                label: browser.isDiscoveringProfiles
                    ? 'Scanning…'
                    : 'Scan Profiles',
                icon: Icons.refresh_rounded,
                variant: SettingsButtonVariant.secondary,
                compact: true,
                loading: browser.isDiscoveringProfiles,
                onTap: browser.isDiscoveringProfiles
                    ? null
                    : () => unawaited(browser.discoverBrowserInstallations()),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SettingsToggleRow(
                    title: 'Grant consent to read local Edge / Chrome profiles',
                    subtitle:
                        'Allows one-click import of Bookmarks JSON and a read-only History snapshot. Turning this off clears imported data immediately.',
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
                  if (browser.lastImport != null) ...[
                    const SizedBox(height: 10),
                    SettingsNoticeBanner(
                      tone: SettingsTone.success,
                      icon: PolyglotIcons.check,
                      message:
                          'Imported ${browser.importedBookmarks.length} bookmarks · ${browser.importedHistory.length} history entries from ${browser.lastImport!.profile.browser.displayName} (${browser.lastImport!.profile.displayName}).',
                    ),
                  ],
                  const SettingsCardDivider(),
                  if (browser.installations.isEmpty)
                    Text(
                      'No Microsoft Edge or Google Chrome installations were detected on this machine.',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    )
                  else
                    for (var idx = 0; idx < browser.installations.length; idx++)
                      _buildInstallationGroup(
                        colors: colors,
                        installation: browser.installations[idx],
                        browser: browser,
                        consentGranted: settings.browserImportConsentGranted,
                        isLast: idx == browser.installations.length - 1,
                      ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // 3. Advanced: Live Edge / Chrome CDP Auth Reuse
            SettingsSectionCard(
              eyebrow: 'ADVANCED · LIVE SESSION BRIDGE',
              title: 'Reuse Live Edge or Chrome Logins (CDP)',
              description:
                  'Already logged in on Edge or Chrome? Attach to a user-approved localhost DevTools port so Polyglot can reuse those active logins without signing in again.',
              trailing: SettingsToggleSwitch(
                value: settings.cdpAttachEnabled,
                onChanged: (v) =>
                    unawaited(widget.settingsService.setCdpAttachEnabled(v)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: SettingsTextField(
                          controller: _cdpUrlController,
                          mono: true,
                          leadingIcon: Icons.cable_rounded,
                          hintText: 'http://127.0.0.1:9222',
                          onSubmitted: (v) => unawaited(
                            widget.settingsService.setCdpEndpointUrl(v),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SettingsButton(
                        label: browser.isProbingCdp
                            ? 'Testing…'
                            : 'Test Connection',
                        icon: Icons.bolt_rounded,
                        variant: SettingsButtonVariant.secondary,
                        loading: browser.isProbingCdp,
                        onTap: browser.isProbingCdp
                            ? null
                            : () async {
                                await widget.settingsService.setCdpEndpointUrl(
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
                          ? 'Connected to ${cdpProbe.browserVersion ?? 'Chromium CDP'} (${cdpProbe.pages.length} open tabs).'
                          : (cdpProbe.error ??
                                'Could not reach localhost CDP endpoint. Launch a debug profile below or enable remote debugging in Chrome.'),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      SettingsButton(
                        label: 'Launch Edge Debug',
                        icon: Icons.launch_rounded,
                        variant: SettingsButtonVariant.secondary,
                        compact: true,
                        onTap: () => unawaited(
                          browser.launchDebugBrowserProfile(
                            ChromiumBrowserKind.edge,
                          ),
                        ),
                      ),
                      SettingsButton(
                        label: 'Launch Chrome Debug',
                        icon: Icons.launch_rounded,
                        variant: SettingsButtonVariant.secondary,
                        compact: true,
                        onTap: () => unawaited(
                          browser.launchDebugBrowserProfile(
                            ChromiumBrowserKind.chrome,
                          ),
                        ),
                      ),
                      SettingsButton(
                        label: 'Copy chrome://inspect URL',
                        icon: PolyglotIcons.copy,
                        variant: SettingsButtonVariant.quiet,
                        compact: true,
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
                                'Copied chrome://inspect/#remote-debugging — open it in Chrome to enable consented remote debugging.';
                          });
                        },
                      ),
                    ],
                  ),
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
    required bool consentGranted,
    required bool isLast,
  }) {
    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                installation.browser.displayName,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                  weight: FontWeight.w600,
                ),
              ),
              if (installation.appBoundEncryptionDetected) ...[
                const SizedBox(width: 8),
                const SettingsStatusBadge(
                  label: 'ABE v20 COOKIES PROTECTED',
                  tone: SettingsTone.warning,
                ),
              ],
            ],
          ),
          const SizedBox(height: 7),
          if (installation.profiles.isEmpty)
            Text(
              'Installed, but no user profiles were found in ${installation.userDataDir}.',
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
                            '${prof.profileDirName} · '
                            '${prof.hasBookmarks ? 'Bookmarks available' : 'No bookmarks'} · '
                            '${prof.hasHistory ? 'History available' : 'No history'}',
                            style: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    SettingsButton(
                      label: browser.isImporting ? 'Importing…' : 'Import',
                      icon: Icons.download_rounded,
                      variant: consentGranted
                          ? SettingsButtonVariant.primary
                          : SettingsButtonVariant.secondary,
                      compact: true,
                      loading: browser.isImporting,
                      tooltip: consentGranted
                          ? 'Import bookmarks and read-only history from ${prof.displayName}'
                          : 'Turn on the consent toggle above before importing',
                      onTap: consentGranted && !browser.isImporting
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
