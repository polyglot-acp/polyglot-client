import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/chromium_profile_importer.dart';
import '../../../services/app_settings.dart';
import '../../../services/built_in_browser_service.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';

/// Settings tab for Polyglot's Built-in Desktop Browser (`M4-J`), consented
/// Microsoft Edge & Google Chrome profile/bookmarks/history import, and
/// sanctioned live auth reuse (WebView2/WKWebView cookies, CDP, MV3 Extension).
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

  @override
  void initState() {
    super.initState();
    _launchUrlController = TextEditingController(text: 'https://github.com');
    _cdpUrlController = TextEditingController(
      text: widget.settingsService.settings.cdpEndpointUrl,
    );
    if (!widget.browserService.hasCheckedAvailability) {
      unawaited(widget.browserService.checkAvailability());
    }
    if (widget.browserService.installations.isEmpty &&
        !widget.browserService.isDiscoveringProfiles) {
      unawaited(widget.browserService.discoverBrowserInstallations());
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
        : 'https://$raw';
    final ok = await widget.browserService.openUrl(
      url,
      brightness: Theme.of(context).brightness,
    );
    if (!mounted) return;
    setState(() {
      _statusNotice = ok
          ? 'Opened $url in Polyglot Built-in Browser. Sign in to unlock authenticated website chips.'
          : (widget.browserService.lastError ?? 'Failed to open browser.');
    });
  }

  Future<void> _importProfile(ChromiumProfileInfo profile) async {
    final result = await widget.browserService.importFromProfile(profile);
    if (!mounted) return;
    setState(() {
      if (result != null) {
        _statusNotice =
            'Imported ${result.bookmarks.length} bookmarks & ${result.history.length} history entries from ${profile.browser.displayName} (${profile.displayName}).';
      } else {
        _statusNotice =
            widget.browserService.lastError ?? 'Profile import skipped.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final settings = widget.settingsService.settings;
    final browser = widget.browserService;
    final domains = browser.authenticatedDomains;
    final cdpProbe = browser.lastCdpProbe;

    return ListenableBuilder(
      listenable: Listenable.merge([widget.settingsService, browser]),
      builder: (context, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // 1. Built-in Browser Runtime & Active Session Cookies
            _SectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(Icons.web_rounded, size: 17, color: colors.accentPrimary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Polyglot Built-in Browser',
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 13.5,
                                weight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              'Native Edge WebView2 (Windows) / WKWebView (macOS) with persistent session cookies for interactive website chips',
                              style: PolyglotTypography.uiLabel(
                                colors.textMuted,
                                size: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: settings.builtInBrowserEnabled,
                        onChanged: widget.settingsService.setBuiltInBrowserEnabled,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _ToggleRow(
                    title: 'Open web links in Built-in Browser by default',
                    subtitle:
                        'When off, Ctrl/⌘+Click opens your OS default browser while normal clicks open interactive chip popovers',
                    value: settings.openWebLinksInBuiltInBrowser,
                    onChanged:
                        widget.settingsService.setOpenWebLinksInBuiltInBrowser,
                  ),
                  const SizedBox(height: 8),
                  _ToggleRow(
                    title: 'Expose Browser MCP server to ACP agents',
                    subtitle:
                        'Equips Codex, Grok, Antigravity & Custom ACP with loopback browser navigation & consented history search',
                    value: settings.browserMcpEnabled,
                    onChanged: widget.settingsService.setBrowserMcpEnabled,
                  ),
                  const SizedBox(height: 12),
                  // Quick launch bar
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _launchUrlController,
                          style: PolyglotTypography.mono(
                            colors.textPrimary,
                            size: 11.5,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            hintText: 'https://github.com',
                            filled: true,
                            fillColor: colors.bgCanvas,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(7),
                              borderSide: BorderSide(color: colors.borderSubtle),
                            ),
                          ),
                          onSubmitted: (_) => _openBrowser(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _PillButton(
                        label: 'Open Browser',
                        icon: Icons.open_in_browser_rounded,
                        primary: true,
                        onTap: settings.builtInBrowserEnabled
                            ? _openBrowser
                            : null,
                      ),
                      const SizedBox(width: 6),
                      _PillButton(
                        label: 'Sync Cookies',
                        icon: Icons.sync_rounded,
                        onTap: () async {
                          final count = await browser.syncCookiesFromActiveWindow();
                          if (!mounted) return;
                          setState(() {
                            _statusNotice =
                                'Synced $count scoped session cookies across ${browser.authenticatedDomains.length} domains.';
                          });
                        },
                      ),
                      const SizedBox(width: 6),
                      _PillButton(
                        label: 'Clear',
                        icon: PolyglotIcons.close,
                        onTap: () async {
                          await browser.clearSessionData();
                          if (!mounted) return;
                          setState(() {
                            _statusNotice = 'Cleared built-in browser cookies & session storage.';
                          });
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // Authenticated session domains indicator
                  Row(
                    children: [
                      Icon(
                        domains.isNotEmpty
                            ? Icons.verified_user_outlined
                            : Icons.cookie_outlined,
                        size: 13,
                        color: domains.isNotEmpty
                            ? colors.statusOk
                            : colors.textMuted,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          domains.isNotEmpty
                              ? 'Signed-in chip sessions (${domains.length} domains, ${browser.totalCookieCount} cookies):'
                              : 'No synced browser cookies yet — open a site above and sign in once.',
                          style: PolyglotTypography.uiLabel(
                            domains.isNotEmpty
                                ? colors.statusOk
                                : colors.textMuted,
                            size: 11,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (domains.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 5,
                      children: [
                        for (final host in domains.take(10))
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              color: colors.statusOk.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              host,
                              style: PolyglotTypography.monoBadge(
                                colors.statusOk,
                                size: 10,
                              ),
                            ),
                          ),
                        if (domains.length > 10)
                          Text(
                            '+${domains.length - 10} more',
                            style: PolyglotTypography.monoBadge(
                              colors.textMuted,
                              size: 10,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),

            if (_statusNotice != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: colors.bgAccentSubtle.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _statusNotice!,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 11.5,
                  ),
                ),
              ),
            ],

            const SizedBox(height: 14),

            // 2. Consented Edge & Chrome Profile Import
            _SectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(
                        'EDGE & CHROME PROFILE IMPORT (CONSENT REQUIRED)',
                        style: PolyglotTypography.monoBadge(
                          colors.textMuted,
                          size: 10,
                        ),
                      ),
                      const Spacer(),
                      _PillButton(
                        label: browser.isDiscoveringProfiles
                            ? 'Scanning…'
                            : 'Scan Profiles',
                        icon: Icons.refresh_rounded,
                        onTap: browser.isDiscoveringProfiles
                            ? null
                            : browser.discoverBrowserInstallations,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _ToggleRow(
                    title: 'I explicitly consent to import local Edge / Chrome profiles',
                    subtitle:
                        'Reads profile metadata, Bookmarks JSON, and a safe read-only History snapshot. Never decrypts raw disk cookies.',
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
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: colors.statusOk.withValues(alpha: 0.11),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            PolyglotIcons.check,
                            size: 13,
                            color: colors.statusOk,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              'Imported ${browser.importedBookmarks.length} bookmarks · '
                              '${browser.importedHistory.length} history entries from '
                              '${browser.lastImport!.profile.browser.displayName} '
                              '(${browser.lastImport!.profile.displayName})',
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 11.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  if (browser.installations.isEmpty)
                    Text(
                      'No local Microsoft Edge or Google Chrome profiles detected yet.',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                      ),
                    )
                  else
                    for (final inst in browser.installations) ...[
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Text(
                                  inst.browser.displayName,
                                  style: PolyglotTypography.uiLabel(
                                    colors.textPrimary,
                                    size: 12.5,
                                    weight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                if (inst.appBoundEncryptionDetected)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: (isDark
                                              ? const Color(0xFFF59E0B)
                                              : const Color(0xFFD97706))
                                          .withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      'ABE v20 protected cookies',
                                      style: PolyglotTypography.monoBadge(
                                        isDark
                                            ? const Color(0xFFF59E0B)
                                            : const Color(0xFFD97706),
                                        size: 9,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            if (inst.profiles.isEmpty)
                              Text(
                                'Executable found; no user profiles discovered in ${inst.userDataDir}.',
                                style: PolyglotTypography.uiLabel(
                                  colors.textMuted,
                                  size: 11,
                                ),
                              )
                            else
                              for (final prof in inst.profiles.take(4))
                                Container(
                                  margin: const EdgeInsets.only(bottom: 6),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.bgCanvas,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: colors.borderSubtle,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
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
                                            Text(
                                              '${prof.profileDirName} · '
                                              '${prof.hasBookmarks ? 'Bookmarks' : 'No bookmarks'} · '
                                              '${prof.hasHistory ? 'History' : 'No history'}',
                                              style: PolyglotTypography.mono(
                                                colors.textMuted,
                                                size: 10,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      _PillButton(
                                        label: browser.isImporting
                                            ? 'Importing…'
                                            : 'Import',
                                        icon: Icons.download_rounded,
                                        primary:
                                            settings.browserImportConsentGranted,
                                        onTap:
                                            settings.browserImportConsentGranted &&
                                                !browser.isImporting
                                            ? () => _importProfile(prof)
                                            : null,
                                      ),
                                    ],
                                  ),
                                ),
                          ],
                        ),
                      ),
                    ],
                ],
              ),
            ),

            const SizedBox(height: 14),

            // 3. Sanctioned Live Auth Reuse (CDP + MV3 Companion Extension)
            _SectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'LIVE EDGE / CHROME AUTH REUSE (SANCTIONED)',
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 10,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Modern Windows Chrome 127+ and Edge 130+ lock disk cookies with App-Bound Encryption (v20). '
                    'Reuse live logins safely via Chrome chrome://inspect/#remote-debugging, a dedicated Edge/Chrome CDP debug profile, '
                    'or the bundled MV3 Companion Extension (extensions/polyglot-browser-bridge).',
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 11.5,
                    ),
                  ),
                  const SizedBox(height: 10),
                  _ToggleRow(
                    title: 'Attach to localhost Edge / Chrome CDP session',
                    subtitle:
                        'Reads scoped session cookies from your user-approved localhost DevTools port',
                    value: settings.cdpAttachEnabled,
                    onChanged: widget.settingsService.setCdpAttachEnabled,
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _cdpUrlController,
                          style: PolyglotTypography.mono(
                            colors.textPrimary,
                            size: 11.5,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            hintText: 'http://127.0.0.1:9222',
                            filled: true,
                            fillColor: colors.bgCanvas,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(7),
                              borderSide: BorderSide(color: colors.borderSubtle),
                            ),
                          ),
                          onSubmitted: (v) =>
                              widget.settingsService.setCdpEndpointUrl(v),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _PillButton(
                        label: browser.isProbingCdp ? 'Testing…' : 'Test CDP',
                        icon: Icons.cable_rounded,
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
                    const SizedBox(height: 8),
                    Text(
                      cdpProbe.connected
                          ? 'Connected: ${cdpProbe.browserVersion ?? 'Chromium CDP'} (${cdpProbe.pages.length} open tabs)'
                          : (cdpProbe.error ?? 'Not connected'),
                      style: PolyglotTypography.mono(
                        cdpProbe.connected ? colors.statusOk : colors.textMuted,
                        size: 10.5,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _PillButton(
                        label: 'Launch Edge Debug Profile',
                        icon: Icons.launch_rounded,
                        onTap: () => browser.launchDebugBrowserProfile(
                          ChromiumBrowserKind.edge,
                        ),
                      ),
                      _PillButton(
                        label: 'Launch Chrome Debug Profile',
                        icon: Icons.launch_rounded,
                        onTap: () => browser.launchDebugBrowserProfile(
                          ChromiumBrowserKind.chrome,
                        ),
                      ),
                      _PillButton(
                        label: 'Copy chrome://inspect URL',
                        icon: PolyglotIcons.copy,
                        onTap: () async {
                          await Clipboard.setData(
                            const ClipboardData(
                              text: 'chrome://inspect/#remote-debugging',
                            ),
                          );
                          if (!mounted) return;
                          setState(() {
                            _statusNotice =
                                'Copied chrome://inspect/#remote-debugging — paste in Chrome to enable native consented remote debugging.';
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
}

final class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(11),
      ),
      child: child,
    );
  }
}

final class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                  weight: FontWeight.w500,
                ),
              ),
              Text(
                subtitle,
                style: PolyglotTypography.uiLabel(colors.textMuted, size: 11),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Switch(value: value, onChanged: onChanged),
      ],
    );
  }
}

final class _PillButton extends StatelessWidget {
  const _PillButton({
    required this.label,
    required this.icon,
    this.onTap,
    this.primary = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = onTap != null;
    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6.5),
          decoration: BoxDecoration(
            color: primary ? colors.accentPrimary : colors.bgCanvas,
            borderRadius: BorderRadius.circular(7),
            border: primary ? null : Border.all(color: colors.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 13,
                color: primary ? Colors.white : colors.textSecondary,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: PolyglotTypography.uiLabel(
                  primary ? Colors.white : colors.textPrimary,
                  size: 11.5,
                  weight: primary ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
