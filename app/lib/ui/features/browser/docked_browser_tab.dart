import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/cef_browser_engine.dart';
import '../../../infra/managed_cdp_browser.dart';
import '../../../infra/platform_browser.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/built_in_browser_service.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';

/// Unified cross-platform multi-tab side-panel Browser hosted inside
/// `ContextPanel` (`M4-J`).
///
/// Backed by [ManagedCdpBrowserEngine] (Windows, macOS, and Linux):
/// - Real multi-tab strip (`+` new tab, close `×`, middle-click close, and
///   live sync with tabs created by `@playwright/mcp`, `chrome-devtools-mcp`,
///   `browser_tabs`, or `target="_blank"` links)
/// - Live interactive CDP viewport (`Page.startScreencast` + mouse, wheel,
///   keyboard, clipboard, and OS IME forwarding), paused automatically when
///   hidden for 0% background CPU/GPU
/// - Recessed URL bar with live autocomplete from consented Edge/Chrome
///   Bookmarks & History
/// - **Pop out** button to open the current page in a standalone native window
///   (`desktop_webview_window`) whenever desired
final class DockedBrowserTab extends StatefulWidget {
  const DockedBrowserTab({
    super.key,
    required this.browserService,
    required this.settingsService,
    this.onOpenSettings,
    this.isVisible = true,
  });

  final BuiltInBrowserService browserService;
  final SettingsService settingsService;
  final VoidCallback? onOpenSettings;

  /// Whether the Browser tab is currently visible on screen. When `false`,
  /// CDP screencast streaming pauses cleanly for 0% idle overhead.
  final bool isVisible;

  @override
  State<DockedBrowserTab> createState() => _DockedBrowserTabState();
}

final class _DockedBrowserTabState extends State<DockedBrowserTab> {
  static const List<(String label, String url)> _quickSites = [
    ('GitHub', 'https://github.com'),
    ('Linear', 'https://linear.app'),
    ('Figma', 'https://www.figma.com'),
    ('Notion', 'https://www.notion.so'),
    ('YouTube', 'https://www.youtube.com'),
    ('arXiv', 'https://arxiv.org'),
  ];

  final TextEditingController _urlController = TextEditingController();
  final FocusNode _urlFocusNode = FocusNode(debugLabel: 'docked-browser-url');
  final ScrollController _tabStripScroll = ScrollController();

  bool _showSuggestions = false;
  bool _startingEngine = false;
  String? _lastSyncedUrl;
  late Listenable _mergedListenable;

  ManagedCdpBrowserEngine get _engine => widget.browserService.cdpEngine;
  CefBrowserEngine get _cefEngine => widget.browserService.cefEngine;

  bool get _usingCef =>
      !widget.settingsService.settings.cdpAttachEnabled &&
      (_cefEngine.isRunning ||
          (!_engine.isRunning &&
              _cefEngine.isSupported &&
              !_cefEngine.isUnavailable));

  String? get _activeUrl => _usingCef ? _cefEngine.currentUrl : _engine.currentUrl;
  BrowserTabInfo? get _activeTab =>
      _usingCef ? _cefEngine.activeTab : _engine.activeTab;
  List<BrowserTabInfo> get _engineTabs =>
      _usingCef ? _cefEngine.tabs : _engine.tabs;
  bool get _engineIsRunning =>
      _usingCef ? _cefEngine.isRunning : _engine.isRunning;
  bool get _engineCanGoBack =>
      _usingCef ? _cefEngine.canGoBack : _engine.canGoBack;
  bool get _engineCanGoForward =>
      _usingCef ? _cefEngine.canGoForward : _engine.canGoForward;
  bool get _engineIsLoading =>
      _usingCef ? _cefEngine.isLoading : _engine.isLoading;
  double get _engineLoadProgress =>
      _usingCef ? _cefEngine.loadProgress : _engine.loadProgress;
  String? get _engineLastError =>
      _usingCef ? _cefEngine.lastError : _engine.lastError;

  void _rebuildMergedListenable() {
    _mergedListenable = Listenable.merge([
      widget.browserService,
      widget.settingsService,
      _engine,
      _cefEngine,
    ]);
  }

  static bool _isHttpUrl(String? url) =>
      url != null && (url.startsWith('http://') || url.startsWith('https://'));

  static bool _isErrorPageUrl(String? url) =>
      url != null &&
      (url.startsWith('chrome-error://') || url.startsWith('edge-error://'));

  static bool _isViewportUrl(String? url) =>
      _isHttpUrl(url) || _isErrorPageUrl(url);

  void _maybeRestoreSuspendedCefTabs() {
    if (_usingCef && _cefEngine.hasSuspendedTabs && !_cefEngine.isRunning) {
      unawaited(_cefEngine.ensureRunning());
    }
  }

  @override
  void initState() {
    super.initState();
    _rebuildMergedListenable();
    _urlFocusNode.addListener(_onUrlFocusChanged);
    _engine.addListener(_onEngineChanged);
    _cefEngine.addListener(_onEngineChanged);
    widget.browserService.setViewportVisible(widget.isVisible);

    final pending = widget.browserService.consumePendingDockedUrl();
    if (pending != null && pending.isNotEmpty) {
      _urlController.text = pending;
      _lastSyncedUrl = pending;
      unawaited(_navigateActiveTab(pending));
    } else {
      _syncUrlFieldFromEngine();
      if (widget.isVisible) {
        _maybeRestoreSuspendedCefTabs();
      }
    }
  }

  @override
  void didUpdateWidget(covariant DockedBrowserTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.browserService != widget.browserService ||
        oldWidget.settingsService != widget.settingsService) {
      _rebuildMergedListenable();
    }
    if (oldWidget.isVisible != widget.isVisible) {
      widget.browserService.setViewportVisible(widget.isVisible);
      if (!widget.isVisible) {
        if (_urlFocusNode.hasFocus) {
          _urlFocusNode.unfocus();
        }
        unawaited(_cefEngine.blurAllTabs());
      } else {
        _maybeRestoreSuspendedCefTabs();
      }
    }
    if (oldWidget.browserService != widget.browserService) {
      oldWidget.browserService.cdpEngine.removeListener(_onEngineChanged);
      oldWidget.browserService.cefEngine.removeListener(_onEngineChanged);
      _engine.addListener(_onEngineChanged);
      _cefEngine.addListener(_onEngineChanged);
      widget.browserService.setViewportVisible(widget.isVisible);
      _syncUrlFieldFromEngine();
      if (widget.isVisible) {
        _maybeRestoreSuspendedCefTabs();
      }
    }
  }

  @override
  void dispose() {
    widget.browserService.setViewportVisible(false);
    unawaited(_cefEngine.blurAllTabs());
    _engine.removeListener(_onEngineChanged);
    _cefEngine.removeListener(_onEngineChanged);
    _urlFocusNode.removeListener(_onUrlFocusChanged);
    _urlFocusNode.dispose();
    _urlController.dispose();
    _tabStripScroll.dispose();
    super.dispose();
  }

  void _onEngineChanged() {
    if (!mounted) return;
    _syncUrlFieldFromEngine();
  }

  void _syncUrlFieldFromEngine() {
    final url = _activeUrl;
    final display = _isHttpUrl(url) ? url! : '';
    if (!_urlFocusNode.hasFocus && _lastSyncedUrl != display) {
      _lastSyncedUrl = display;
      _urlController.text = display;
    }
  }

  void _onUrlFocusChanged() {
    if (!mounted) return;
    if (_urlFocusNode.hasFocus) {
      unawaited(_cefEngine.blurAllTabs());
      _urlController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _urlController.text.length,
      );
      setState(() => _showSuggestions = true);
    } else {
      Future<void>.delayed(const Duration(milliseconds: 140), () {
        if (mounted && !_urlFocusNode.hasFocus && _showSuggestions) {
          setState(() => _showSuggestions = false);
        }
      });
    }
  }

  String _normalizeUrlInput(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (trimmed.contains(' ') || !trimmed.contains('.')) {
      final q = Uri.encodeQueryComponent(trimmed);
      return 'https://www.google.com/search?q=$q';
    }
    return 'https://$trimmed';
  }

  Future<bool> _ensureEngineStarted() async {
    final settings = widget.settingsService.settings;
    if (!settings.cdpAttachEnabled && _cefEngine.isRunning) return true;
    if (_engine.isRunning) return true;
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context);
    if (dpr != null && dpr >= 1.0) {
      final box = context.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize && box.size.width >= 100) {
        _engine.setViewportSize(
          box.size.width.round(),
          (box.size.height - 76).clamp(240, 1800).round(),
          deviceScaleFactor: dpr,
        );
      }
    }
    if (mounted) setState(() => _startingEngine = true);
    try {
      if (!settings.cdpAttachEnabled &&
          _cefEngine.isSupported &&
          !_cefEngine.isUnavailable) {
        final cefEndpoint = await _cefEngine.ensureRunning();
        if (cefEndpoint != null) {
          return true;
        }
      }
      final external = settings.cdpAttachEnabled
          ? settings.cdpEndpointUrl
          : null;
      final endpoint = await _engine.ensureRunning(
        externalEndpointUrl: external,
      );
      if (endpoint != null) {
        _engine.setViewportVisible(widget.isVisible);
      }
      return endpoint != null;
    } finally {
      if (mounted) setState(() => _startingEngine = false);
    }
  }

  Future<void> _navigateActiveTab(String rawUrl) async {
    final normalized = _normalizeUrlInput(rawUrl);
    if (normalized.isEmpty) return;
    final uri = Uri.tryParse(normalized);
    if (uri != null && widget.browserService.isDomainBlocked(uri)) {
      return;
    }
    if (mounted) {
      setState(() {
        _showSuggestions = false;
        _lastSyncedUrl = normalized;
        _urlController.text = normalized;
      });
    }
    final ready = await _ensureEngineStarted();
    if (!ready) return;
    if (_usingCef) {
      await _cefEngine.navigate(normalized);
    } else {
      await _engine.navigate(normalized);
    }
  }

  Future<void> _openNewTab({String url = 'about:blank'}) async {
    final ready = await _ensureEngineStarted();
    if (!ready) return;
    if (_usingCef) {
      await _cefEngine.newTab(url: url);
    } else {
      await _engine.newTab(url: url);
    }
    if (url == 'about:blank' && mounted) {
      _urlController.clear();
      _lastSyncedUrl = '';
      _urlFocusNode.requestFocus();
    }
  }

  Future<void> _closeTab(BrowserTabInfo tab) async {
    if (!_engineIsRunning) return;
    if (_engineTabs.length <= 1) {
      // Closing the last tab returns cleanly to a fresh New Tab start page.
      if (_usingCef) {
        await _cefEngine.navigate('about:blank');
      } else {
        await _engine.navigate('about:blank');
      }
      if (mounted) {
        _urlController.clear();
        _lastSyncedUrl = '';
      }
      return;
    }
    if (_usingCef) {
      await _cefEngine.closeTab(tab.id);
    } else {
      await _engine.closeTab(tab.id);
    }
  }

  Future<void> _popOutCurrentPage() async {
    final current = _activeUrl;
    final target = _isHttpUrl(current) ? current! : 'https://github.com';
    await widget.browserService.openUrl(
      target,
      brightness: Theme.of(context).brightness,
      popOut: true,
    );
  }

  List<Map<String, Object?>> _autocompleteEntries() {
    final query = _urlController.text.trim();
    final active = _activeUrl ?? '';
    return widget.browserService.searchImportedEntries(
      query == active ? '' : query,
      limit: 6,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;

    return ListenableBuilder(
      listenable: _mergedListenable,
      builder: (context, _) {
        final settings = widget.settingsService.settings;
        final domains = widget.browserService.authenticatedDomains;
        final activeTab = _activeTab;
        final currentUrl = activeTab?.url;
        final hasLivePage = _isViewportUrl(currentUrl);
        final hasHttpUrl = _isHttpUrl(currentUrl);
        final isLoading = _startingEngine || _engineIsLoading;
        final liveTabs = _engineTabs;
        final tabs = liveTabs.isNotEmpty
            ? liveTabs
            : <BrowserTabInfo>[
                BrowserTabInfo(
                  id: 'placeholder-new-tab',
                  title: l10n.browserTabNewTab,
                  url: 'about:blank',
                  isActive: true,
                ),
              ];
        final suggestions = _showSuggestions
            ? _autocompleteEntries()
            : const <Map<String, Object?>>[];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1. Multi-tab strip
            if (settings.builtInBrowserEnabled)
              _buildTabStrip(colors: colors, l10n: l10n, tabs: tabs),

            // 2. Compact navigation & URL toolbar
            Container(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 7),
              color: colors.bgSubtle,
              child: Row(
                children: [
                  PolyglotIconButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: l10n.browserTabBackTooltip,
                    size: 14,
                    padding: const EdgeInsets.all(5),
                    onPressed: _engineCanGoBack
                        ? () => unawaited(
                            _usingCef ? _cefEngine.goBack() : _engine.goBack(),
                          )
                        : null,
                  ),
                  PolyglotIconButton(
                    icon: Icons.arrow_forward_rounded,
                    tooltip: l10n.browserTabForwardTooltip,
                    size: 14,
                    padding: const EdgeInsets.all(5),
                    onPressed: _engineCanGoForward
                        ? () => unawaited(
                            _usingCef
                                ? _cefEngine.goForward()
                                : _engine.goForward(),
                          )
                        : null,
                  ),
                  PolyglotIconButton(
                    icon: isLoading
                        ? PolyglotIcons.close
                        : Icons.refresh_rounded,
                    tooltip: isLoading
                        ? l10n.browserTabStopLoadingTooltip
                        : l10n.browserTabReloadTooltip,
                    size: 14,
                    padding: const EdgeInsets.all(5),
                    onPressed: _engineIsRunning && hasLivePage
                        ? () => unawaited(
                            isLoading
                                ? (_usingCef
                                      ? _cefEngine.stopLoading()
                                      : _engine.stopLoading())
                                : (_usingCef
                                      ? _cefEngine.reload()
                                      : _engine.reload()),
                          )
                        : null,
                  ),
                  const SizedBox(width: 5),
                  // Recessed URL input
                  Expanded(
                    child: Container(
                      height: 28,
                      padding: const EdgeInsets.symmetric(horizontal: 9),
                      decoration: BoxDecoration(
                        color: colors.bgCanvas,
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(
                          color: _urlFocusNode.hasFocus
                              ? colors.accentPrimary.withValues(alpha: 0.75)
                              : colors.borderSubtle.withValues(alpha: 0.8),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            (currentUrl ?? '').startsWith('https://')
                                ? Icons.lock_outline_rounded
                                : Icons.public_rounded,
                            size: 12.5,
                            color: (currentUrl ?? '').startsWith('https://')
                                ? colors.statusOk
                                : colors.textMuted,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: TextField(
                              controller: _urlController,
                              focusNode: _urlFocusNode,
                              onChanged: (_) => setState(() {}),
                              onSubmitted: (value) {
                                _urlFocusNode.unfocus();
                                unawaited(_navigateActiveTab(value));
                              },
                              style: PolyglotTypography.mono(
                                colors.textPrimary,
                                size: 11.5,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                border: InputBorder.none,
                                contentPadding: const EdgeInsets.symmetric(
                                  vertical: 6,
                                ),
                                hintText: l10n.browserTabAddressHint,
                                hintStyle: PolyglotTypography.mono(
                                  colors.textMuted,
                                  size: 11.5,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (domains.isNotEmpty)
                    Tooltip(
                      message: l10n.browserTabSignedInTooltip(
                        domains.length,
                        domains.take(5).join(', '),
                      ),
                      child: PolyglotChip(
                        onTap: () => unawaited(
                          widget.browserService.syncCookiesFromActiveWindow(),
                        ),
                        borderRadius: 6,
                        backgroundColor: colors.statusOk.withValues(
                          alpha: 0.13,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6.5,
                          vertical: 4,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            StatusDot(
                              color: colors.statusOk,
                              size: 5,
                              glow: false,
                            ),
                            const SizedBox(width: 4.5),
                            Text(
                              '${domains.length}',
                              style: PolyglotTypography.monoBadge(
                                colors.statusOk,
                                size: 10,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  PolyglotIconButton(
                    icon: Icons.picture_in_picture_alt_rounded,
                    tooltip: l10n.browserTabPopOutTooltip,
                    size: 14,
                    padding: const EdgeInsets.all(5),
                    onPressed: () => unawaited(_popOutCurrentPage()),
                  ),
                  if (hasHttpUrl)
                    PolyglotIconButton(
                      icon: Icons.open_in_new_rounded,
                      tooltip: l10n.browserTabOpenSystemTooltip,
                      size: 13.5,
                      padding: const EdgeInsets.all(5),
                      onPressed: () =>
                          unawaited(PlatformBrowser.openUrl(currentUrl!)),
                    ),
                ],
              ),
            ),

            // Slim loading progress hairline
            if (isLoading && _engineLoadProgress < 1.0)
              LinearProgressIndicator(
                value: _startingEngine ? null : _engineLoadProgress,
                minHeight: 2,
                backgroundColor: colors.borderSubtle.withValues(alpha: 0.25),
                valueColor: AlwaysStoppedAnimation<Color>(colors.accentPrimary),
              )
            else
              Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle.withValues(alpha: 0.4),
              ),

            // 3. Viewport + Start Page + URL autocomplete overlay
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final viewportSize = constraints.biggest;
                  final dpr = MediaQuery.devicePixelRatioOf(context);
                  if (viewportSize.width >= 100 && viewportSize.height >= 100) {
                    // Sync viewport size & display DPR even while the Start Page
                    // is visible so headless Chromium boots at exact HiDPI scale.
                    _engine.setViewportSize(
                      viewportSize.width.round(),
                      viewportSize.height.round(),
                      deviceScaleFactor: dpr,
                    );
                  }
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      if (!settings.builtInBrowserEnabled)
                        _buildDisabledState(colors, l10n)
                      else if (_engineLastError != null && !_engineIsRunning)
                        _buildEngineErrorState(colors, l10n, _engineLastError!)
                      else if (!hasLivePage && !_startingEngine)
                        _buildStartPage(colors, l10n)
                      else if (_usingCef)
                        _buildCefViewportStack(colors, l10n, liveTabs)
                      else
                        _LiveCdpViewport(
                          engine: _engine,
                          isStarting: _startingEngine,
                          currentUrl: currentUrl,
                          onPopOut: () => unawaited(_popOutCurrentPage()),
                        ),

                      // Consented Bookmarks & History autocomplete overlay
                      if (suggestions.isNotEmpty)
                        Positioned(
                          left: 10,
                          right: 10,
                          top: 6,
                          child: Material(
                            color: Colors.transparent,
                            child: Container(
                              decoration: BoxDecoration(
                                color: colors.bgElevated,
                                borderRadius: BorderRadius.circular(9),
                                border: Border.all(color: colors.borderStrong),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  for (var i = 0; i < suggestions.length; i++) ...[
                                    if (i > 0)
                                      Divider(
                                        height: 1,
                                        thickness: 1,
                                        color: colors.borderSubtle.withValues(
                                          alpha: 0.4,
                                        ),
                                      ),
                                    _AutocompleteRow(
                                      entry: suggestions[i],
                                      onTap: () {
                                        final targetUrl =
                                            (suggestions[i]['url'] as String?) ??
                                            '';
                                        _urlFocusNode.unfocus();
                                        if (targetUrl.isNotEmpty) {
                                          unawaited(_navigateActiveTab(targetUrl));
                                        }
                                      },
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTabStrip({
    required PolyglotColors colors,
    required AppLocalizations l10n,
    required List<BrowserTabInfo> tabs,
  }) {
    return Container(
      height: 32,
      padding: const EdgeInsets.fromLTRB(8, 5, 6, 0),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        border: Border(
          bottom: BorderSide(color: colors.borderSubtle.withValues(alpha: 0.35)),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              controller: _tabStripScroll,
              scrollDirection: Axis.horizontal,
              itemCount: tabs.length,
              separatorBuilder: (_, _) => const SizedBox(width: 4),
              itemBuilder: (context, index) {
                final tab = tabs[index];
                final isPlaceholder = tab.id == 'placeholder-new-tab';
                return _BrowserTabChip(
                  tab: tab,
                  canClose:
                      !isPlaceholder &&
                      (_engineTabs.length > 1 || _isHttpUrl(tab.url)),
                  onSelect: () {
                    if (!isPlaceholder) {
                      unawaited(
                        _usingCef
                            ? _cefEngine.selectTab(tab.id)
                            : _engine.selectTab(tab.id),
                      );
                    }
                  },
                  onClose: () => unawaited(_closeTab(tab)),
                );
              },
            ),
          ),
          const SizedBox(width: 4),
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: PolyglotIconButton(
              icon: Icons.add_rounded,
              tooltip: l10n.browserTabNewTabTooltip,
              size: 14,
              padding: const EdgeInsets.all(4),
              onPressed: () => unawaited(_openNewTab()),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCefViewportStack(
    PolyglotColors colors,
    AppLocalizations l10n,
    List<BrowserTabInfo> liveTabs,
  ) {
    if (liveTabs.isEmpty) {
      return ColoredBox(
        color: colors.bgCanvas,
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: colors.accentPrimary,
            ),
          ),
        ),
      );
    }
    var activeIdx = liveTabs.indexWhere((t) => t.id == _cefEngine.activeTabId);
    if (activeIdx < 0) activeIdx = 0;
    return ColoredBox(
      color: colors.bgCanvas,
      child: IndexedStack(
        index: activeIdx,
        children: [
          for (var i = 0; i < liveTabs.length; i++)
            ExcludeFocus(
              key: ValueKey<String>('cef-viewport-focus:${liveTabs[i].id}'),
              excluding: !widget.isVisible || i != activeIdx,
              child: KeyedSubtree(
                key: ValueKey<String>('cef-viewport:${liveTabs[i].id}'),
                child:
                    _cefEngine.buildTabViewport(liveTabs[i].id) ??
                    const SizedBox.shrink(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEngineErrorState(
    PolyglotColors colors,
    AppLocalizations l10n,
    String error,
  ) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.public_off_rounded, size: 28, color: colors.textMuted),
            const SizedBox(height: 10),
            Text(
              l10n.browserTabUnavailableTitle,
              style: PolyglotTypography.uiLabel(
                colors.textPrimary,
                size: 13,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              error,
              textAlign: TextAlign.center,
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 11.5,
                weight: FontWeight.w400,
              ).copyWith(height: 1.4),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                PolyglotChip(
                  onTap: () => unawaited(_popOutCurrentPage()),
                  borderRadius: 7,
                  backgroundColor: colors.accentPrimary,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Text(
                    l10n.browserTabPopOutAction,
                    style: PolyglotTypography.uiLabel(
                      colors.accentOnPrimary,
                      size: 11.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                if (widget.onOpenSettings != null)
                  PolyglotChip(
                    onTap: widget.onOpenSettings,
                    borderRadius: 7,
                    backgroundColor: colors.bgElevated,
                    borderColor: colors.borderSubtle,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    child: Text(
                      l10n.browserTabBrowserSettings,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 11.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStartPage(PolyglotColors colors, AppLocalizations l10n) {
    final bookmarks = widget.browserService.importedBookmarks;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colors.bgElevated,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: colors.borderSubtle.withValues(alpha: 0.45),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.public_rounded,
                      size: 16,
                      color: colors.accentPrimary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.browserTabStartTitle,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 13,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (widget.onOpenSettings != null)
                      PolyglotChip(
                        onTap: widget.onOpenSettings,
                        borderRadius: 6,
                        backgroundColor: colors.bgCanvas,
                        borderColor: colors.borderSubtle,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Text(
                          l10n.sidebarSettings,
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 11,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  l10n.browserTabStartDesc,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                    weight: FontWeight.w400,
                  ).copyWith(height: 1.4),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final site in _quickSites)
                      PolyglotChip(
                        onTap: () => unawaited(_navigateActiveTab(site.$2)),
                        borderRadius: 6.5,
                        backgroundColor: colors.bgCanvas,
                        borderColor: colors.borderSubtle.withValues(alpha: 0.8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 5,
                        ),
                        child: Text(
                          site.$1,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 11.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (bookmarks.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              l10n.browserTabImportedBookmarks(bookmarks.length),
              style: PolyglotTypography.monoBadge(
                colors.textMuted,
                size: 10,
                weight: FontWeight.w600,
              ).copyWith(letterSpacing: 0.8),
            ),
            const SizedBox(height: 6),
            Container(
              decoration: BoxDecoration(
                color: colors.bgElevated,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: colors.borderSubtle.withValues(alpha: 0.45),
                ),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < bookmarks.take(8).length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        thickness: 1,
                        color: colors.borderSubtle.withValues(alpha: 0.35),
                      ),
                    _AutocompleteRow(
                      entry: <String, Object?>{
                        'kind': 'bookmark',
                        'title': bookmarks[i].title,
                        'url': bookmarks[i].url,
                      },
                      onTap: () => unawaited(_navigateActiveTab(bookmarks[i].url)),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDisabledState(PolyglotColors colors, AppLocalizations l10n) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.web_asset_off_rounded, size: 28, color: colors.textMuted),
            const SizedBox(height: 10),
            Text(
              l10n.browserTabDisabledTitle,
              style: PolyglotTypography.uiLabel(
                colors.textPrimary,
                size: 13,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              l10n.browserTabDisabledDesc,
              textAlign: TextAlign.center,
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 11.5,
                weight: FontWeight.w400,
              ).copyWith(height: 1.4),
            ),
            if (widget.onOpenSettings != null) ...[
              const SizedBox(height: 12),
              PolyglotChip(
                onTap: widget.onOpenSettings,
                borderRadius: 7,
                backgroundColor: colors.accentPrimary,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Text(
                  l10n.browserTabOpenBrowserSettings,
                  style: PolyglotTypography.uiLabel(
                    colors.accentOnPrimary,
                    size: 11.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Interactive single tab pill inside the multi-tab strip.
final class _BrowserTabChip extends StatefulWidget {
  const _BrowserTabChip({
    required this.tab,
    required this.canClose,
    required this.onSelect,
    required this.onClose,
  });

  final BrowserTabInfo tab;
  final bool canClose;
  final VoidCallback onSelect;
  final VoidCallback onClose;

  @override
  State<_BrowserTabChip> createState() => _BrowserTabChipState();
}

final class _BrowserTabChipState extends State<_BrowserTabChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final active = widget.tab.isActive;
    final bg = active
        ? colors.bgSubtle
        : _hovered
        ? colors.bgHover
        : Colors.transparent;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Listener(
        onPointerDown: (ev) {
          if (ev.buttons == kMiddleMouseButton && widget.canClose) {
            widget.onClose();
          }
        },
        child: GestureDetector(
          onTap: widget.onSelect,
          child: Container(
            constraints: const BoxConstraints(minWidth: 84, maxWidth: 168),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(7),
              ),
              border: active
                  ? Border(
                      top: BorderSide(
                        color: colors.borderSubtle.withValues(alpha: 0.7),
                      ),
                      left: BorderSide(
                        color: colors.borderSubtle.withValues(alpha: 0.7),
                      ),
                      right: BorderSide(
                        color: colors.borderSubtle.withValues(alpha: 0.7),
                      ),
                    )
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.tab.isLoading)
                  SizedBox(
                    width: 10,
                    height: 10,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.5,
                      color: colors.accentPrimary,
                    ),
                  )
                else
                  Icon(
                    widget.tab.url.startsWith('https://')
                        ? Icons.public_rounded
                        : Icons.tab_rounded,
                    size: 11.5,
                    color: active ? colors.accentPrimary : colors.textMuted,
                  ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    widget.tab.title.isEmpty
                        ? l10n.browserTabNewTab
                        : widget.tab.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      active ? colors.textPrimary : colors.textSecondary,
                      size: 11,
                      weight: active ? FontWeight.w500 : FontWeight.w400,
                    ),
                  ),
                ),
                if (widget.canClose && (active || _hovered)) ...[
                  const SizedBox(width: 4),
                  GestureDetector(
                    onTap: widget.onClose,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: Padding(
                        padding: const EdgeInsets.all(1),
                        child: Icon(
                          PolyglotIcons.close,
                          size: 11,
                          color: colors.textMuted,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Leading+trailing 60 Hz coalescer for high-frequency CDP pointer move and
/// mouse wheel events so hovering and trackpad scrolling never flood the CDP
/// WebSocket or allocate per-pixel RPC timers.
final class CdpInputCoalescer {
  CdpInputCoalescer({
    required this.onDispatchMove,
    required this.onDispatchWheel,
    this.interval = const Duration(milliseconds: 16),
  });

  final void Function({
    required double x,
    required double y,
    required String button,
    required int buttons,
    required int modifiers,
  })
  onDispatchMove;

  final void Function({
    required double x,
    required double y,
    required double deltaX,
    required double deltaY,
    required int modifiers,
  })
  onDispatchWheel;

  final Duration interval;

  Timer? _moveTimer;
  ({double x, double y, String button, int buttons, int modifiers})?
  _pendingMove;

  Timer? _wheelTimer;
  ({double x, double y, double deltaX, double deltaY, int modifiers})?
  _pendingWheel;

  void scheduleMove({
    required double x,
    required double y,
    String button = 'none',
    int buttons = 0,
    int modifiers = 0,
  }) {
    if (_moveTimer == null) {
      onDispatchMove(
        x: x,
        y: y,
        button: button,
        buttons: buttons,
        modifiers: modifiers,
      );
      _moveTimer = Timer(interval, _onMoveCooldownEnd);
    } else {
      _pendingMove = (
        x: x,
        y: y,
        button: button,
        buttons: buttons,
        modifiers: modifiers,
      );
    }
  }

  void _onMoveCooldownEnd() {
    _moveTimer = null;
    final pending = _pendingMove;
    _pendingMove = null;
    if (pending != null) {
      onDispatchMove(
        x: pending.x,
        y: pending.y,
        button: pending.button,
        buttons: pending.buttons,
        modifiers: pending.modifiers,
      );
      _moveTimer = Timer(interval, _onMoveCooldownEnd);
    }
  }

  /// Flushes any queued pointer move immediately (e.g. before click/release).
  void flushMoveNow() {
    _moveTimer?.cancel();
    _moveTimer = null;
    final pending = _pendingMove;
    _pendingMove = null;
    if (pending != null) {
      onDispatchMove(
        x: pending.x,
        y: pending.y,
        button: pending.button,
        buttons: pending.buttons,
        modifiers: pending.modifiers,
      );
    }
  }

  void scheduleWheel({
    required double x,
    required double y,
    required double deltaX,
    required double deltaY,
    int modifiers = 0,
  }) {
    if (_wheelTimer == null) {
      onDispatchWheel(
        x: x,
        y: y,
        deltaX: deltaX,
        deltaY: deltaY,
        modifiers: modifiers,
      );
      _wheelTimer = Timer(interval, _onWheelCooldownEnd);
    } else {
      final prev = _pendingWheel;
      _pendingWheel = (
        x: x,
        y: y,
        deltaX: (prev?.deltaX ?? 0) + deltaX,
        deltaY: (prev?.deltaY ?? 0) + deltaY,
        modifiers: modifiers,
      );
    }
  }

  void _onWheelCooldownEnd() {
    _wheelTimer = null;
    final pending = _pendingWheel;
    _pendingWheel = null;
    if (pending != null) {
      onDispatchWheel(
        x: pending.x,
        y: pending.y,
        deltaX: pending.deltaX,
        deltaY: pending.deltaY,
        modifiers: pending.modifiers,
      );
      _wheelTimer = Timer(interval, _onWheelCooldownEnd);
    }
  }

  void dispose() {
    _moveTimer?.cancel();
    _moveTimer = null;
    _pendingMove = null;
    _wheelTimer?.cancel();
    _wheelTimer = null;
    _pendingWheel = null;
  }
}

/// Interactive live CDP viewport rendering `Page.startScreencast` frames via a
/// single-flight off-UI-thread `ui.Image` decoder (`RawImage`) and forwarding
/// coalesced mouse, wheel, keyboard, clipboard, and OS IME input cleanly.
final class _LiveCdpViewport extends StatefulWidget {
  const _LiveCdpViewport({
    required this.engine,
    required this.isStarting,
    required this.currentUrl,
    required this.onPopOut,
  });

  final ManagedCdpBrowserEngine engine;
  final bool isStarting;
  final String? currentUrl;
  final VoidCallback onPopOut;

  @override
  State<_LiveCdpViewport> createState() => _LiveCdpViewportState();
}

final class _LiveCdpViewportState extends State<_LiveCdpViewport>
    with TextInputClient {
  static const TextEditingValue _readyImeValue = TextEditingValue(
    text: '',
    selection: TextSelection.collapsed(offset: 0),
  );

  final FocusNode _focusNode = FocusNode(debugLabel: 'cdp-browser-viewport');
  TextInputConnection? _textInputConnection;
  TextEditingValue _imeValue = _readyImeValue;

  DateTime? _lastClickTime;
  Offset? _lastClickPos;
  Offset? _lastPointerLocal;
  int _clickStreak = 0;
  String _pressedButton = 'left';

  BrowserViewportFrame? _latestFrame;
  ui.Image? _decodedImage;
  BrowserViewportFrame? _pendingDecodeFrame;
  bool _decoding = false;
  int _lastQueuedRevision = -1;
  final List<ui.Image> _retiredImages = <ui.Image>[];
  bool _disposalScheduled = false;

  late final CdpInputCoalescer _inputCoalescer;

  @override
  void initState() {
    super.initState();
    _inputCoalescer = CdpInputCoalescer(
      onDispatchMove: ({
        required double x,
        required double y,
        required String button,
        required int buttons,
        required int modifiers,
      }) {
        unawaited(
          widget.engine.dispatchMouseEvent(
            type: 'mouseMoved',
            x: x,
            y: y,
            button: button,
            buttons: buttons,
            modifiers: modifiers,
            fireAndForget: true,
          ),
        );
      },
      onDispatchWheel: ({
        required double x,
        required double y,
        required double deltaX,
        required double deltaY,
        required int modifiers,
      }) {
        unawaited(
          widget.engine.dispatchMouseEvent(
            type: 'mouseWheel',
            x: x,
            y: y,
            deltaX: deltaX,
            deltaY: deltaY,
            modifiers: modifiers,
            fireAndForget: true,
          ),
        );
      },
    );
    _focusNode.addListener(_onFocusChanged);
    widget.engine.frameNotifier.addListener(_onFrameUpdated);
    _onFrameUpdated();
  }

  @override
  void didUpdateWidget(covariant _LiveCdpViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.engine != widget.engine) {
      oldWidget.engine.frameNotifier.removeListener(_onFrameUpdated);
      widget.engine.frameNotifier.addListener(_onFrameUpdated);
      _lastQueuedRevision = -1;
      _onFrameUpdated();
    }
  }

  @override
  void dispose() {
    _inputCoalescer.dispose();
    widget.engine.ackScreencastFrame(_pendingDecodeFrame?.screencastSessionId);
    _pendingDecodeFrame = null;
    widget.engine.frameNotifier.removeListener(_onFrameUpdated);
    _closeTextInput();
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    _decodedImage?.dispose();
    _decodedImage = null;
    _disposeRetiredImages();
    super.dispose();
  }

  void _onFrameUpdated() {
    final frame = widget.engine.frameNotifier.value;
    if (frame == null) {
      widget.engine.ackScreencastFrame(_pendingDecodeFrame?.screencastSessionId);
      _pendingDecodeFrame = null;
      _lastQueuedRevision = -1;
      if (_decodedImage != null || _latestFrame != null) {
        final prev = _decodedImage;
        if (mounted) {
          setState(() {
            _decodedImage = null;
            _latestFrame = null;
          });
        } else {
          _decodedImage = null;
          _latestFrame = null;
        }
        if (prev != null) {
          _scheduleImageDispose(prev);
        }
      }
      return;
    }
    if (frame.revision == _lastQueuedRevision) return;
    _lastQueuedRevision = frame.revision;
    _latestFrame = frame;
    final superseded = _pendingDecodeFrame;
    if (superseded != null &&
        superseded.screencastSessionId != frame.screencastSessionId) {
      widget.engine.ackScreencastFrame(superseded.screencastSessionId);
    }
    _pendingDecodeFrame = frame;
    if (!_decoding) {
      unawaited(_drainDecodeQueue());
    }
  }

  Future<void> _drainDecodeQueue() async {
    if (_decoding) return;
    _decoding = true;
    try {
      while (mounted && _pendingDecodeFrame != null) {
        final next = _pendingDecodeFrame!;
        _pendingDecodeFrame = null;
        ui.Codec? codec;
        try {
          codec = await ui.instantiateImageCodec(next.bytes);
          if (!mounted) return;
          final frameInfo = await codec.getNextFrame();
          if (!mounted) {
            frameInfo.image.dispose();
            return;
          }
          final prev = _decodedImage;
          setState(() {
            _decodedImage = frameInfo.image;
            _latestFrame = next;
          });
          if (prev != null) {
            _scheduleImageDispose(prev);
          }
        } catch (_) {
          // Ignore malformed/stub bytes gracefully (e.g., synthetic test bytes).
        } finally {
          codec?.dispose();
          widget.engine.ackScreencastFrame(next.screencastSessionId);
        }
      }
    } finally {
      _decoding = false;
      if (mounted && _pendingDecodeFrame != null) {
        unawaited(_drainDecodeQueue());
      }
    }
  }

  void _scheduleImageDispose(ui.Image image) {
    _retiredImages.add(image);
    if (_disposalScheduled) return;
    _disposalScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _disposalScheduled = false;
      _disposeRetiredImages();
    });
  }

  void _disposeRetiredImages() {
    for (final img in _retiredImages) {
      img.dispose();
    }
    _retiredImages.clear();
  }

  void _onFocusChanged() {
    if (_focusNode.hasFocus) {
      _openTextInput();
    } else {
      _closeTextInput();
    }
  }

  void _openTextInput() {
    if (_textInputConnection != null && _textInputConnection!.attached) {
      _syncImeGeometry();
      return;
    }
    if (!mounted) return;
    final viewId =
        View.maybeOf(context)?.viewId ??
        WidgetsBinding.instance.platformDispatcher.implicitView?.viewId;
    _imeValue = _readyImeValue;
    final conn = TextInput.attach(
      this,
      TextInputConfiguration(
        viewId: viewId,
        inputType: TextInputType.text,
        inputAction: TextInputAction.newline,
        autocorrect: false,
        enableSuggestions: false,
      ),
    );
    _textInputConnection = conn;
    _syncImeGeometry();
    conn.setEditingState(_imeValue);
    conn.show();
  }

  void _syncImeGeometry() {
    final conn = _textInputConnection;
    if (conn == null || !conn.attached || !mounted) return;
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return;
    conn.setEditableSizeAndTransform(
      renderObject.size,
      renderObject.getTransformTo(null),
    );
    final anchor =
        _lastPointerLocal ?? Offset(renderObject.size.width * 0.5, 48);
    final caretRect = Rect.fromLTWH(anchor.dx, anchor.dy, 1, 20);
    conn.setCaretRect(caretRect);
    conn.setComposingRect(caretRect);
  }

  void _closeTextInput() {
    _textInputConnection?.close();
    _textInputConnection = null;
    _imeValue = _readyImeValue;
  }

  // --- TextInputClient (native ASCII + CJK IME commit forwarding) ---

  @override
  TextEditingValue? get currentTextEditingValue => _imeValue;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void updateEditingValue(TextEditingValue value) {
    // Only commit once IME composition finishes so intermediate pinyin/kana
    // syllables are not prematurely inserted.
    if (value.composing.isCollapsed && value.text.isNotEmpty) {
      final committed = value.text;
      _imeValue = _readyImeValue;
      _textInputConnection?.setEditingState(_imeValue);
      unawaited(widget.engine.insertText(committed, fireAndForget: true));
    } else {
      _imeValue = value;
    }
  }

  @override
  void performAction(TextInputAction action) {
    if (action == TextInputAction.newline || action == TextInputAction.done) {
      unawaited(_sendSpecialKey('Enter', 'Enter', 13, text: '\r'));
    }
  }

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void connectionClosed() {
    _textInputConnection = null;
  }

  // --- Coordinate & Modifier helpers ---

  Offset? _mapLocalToViewport(
    Offset local,
    Size widgetSize,
    BrowserViewportFrame? frame,
  ) {
    if (widgetSize.width <= 0 || widgetSize.height <= 0) return null;
    final devW = frame?.deviceWidth ?? widgetSize.width;
    final devH = frame?.deviceHeight ?? widgetSize.height;
    if (devW <= 0 || devH <= 0) return null;

    // Match BoxFit.contain letterboxing math.
    final scale = (widgetSize.width / devW) < (widgetSize.height / devH)
        ? (widgetSize.width / devW)
        : (widgetSize.height / devH);
    final renderedW = devW * scale;
    final renderedH = devH * scale;
    final offsetX = (widgetSize.width - renderedW) / 2.0;
    final offsetY = (widgetSize.height - renderedH) / 2.0;

    final x = ((local.dx - offsetX) / scale).clamp(0.0, devW);
    final y = ((local.dy - offsetY) / scale).clamp(0.0, devH);
    return Offset(x, y);
  }

  int _currentModifiers() {
    final kb = HardwareKeyboard.instance;
    var mods = 0;
    if (kb.isAltPressed) mods |= 1;
    if (kb.isControlPressed) mods |= 2;
    if (kb.isMetaPressed) mods |= 4;
    if (kb.isShiftPressed) mods |= 8;
    return mods;
  }

  static String _mouseButtonName(int buttons) {
    if ((buttons & kSecondaryMouseButton) != 0) return 'right';
    if ((buttons & kMiddleMouseButton) != 0) return 'middle';
    if ((buttons & kPrimaryMouseButton) != 0) return 'left';
    return 'none';
  }

  Future<void> _sendSpecialKey(
    String key,
    String code,
    int vk, {
    int modifiers = 0,
    String? text,
    List<String>? commands,
  }) async {
    await widget.engine.dispatchKeyEvent(
      type: text != null ? 'keyDown' : 'rawKeyDown',
      key: key,
      code: code,
      windowsVirtualKeyCode: vk,
      text: text,
      modifiers: modifiers,
      commands: commands,
      fireAndForget: true,
    );
    await widget.engine.dispatchKeyEvent(
      type: 'keyUp',
      key: key,
      code: code,
      windowsVirtualKeyCode: vk,
      modifiers: modifiers,
      fireAndForget: true,
    );
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    // Do not steal Space, Enter, Backspace, Escape, or Arrow keys while the
    // native OS IME is actively composing CJK/dead-key candidates.
    if (_imeValue.composing.isValid && !_imeValue.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }

    final kb = HardwareKeyboard.instance;
    final primaryMod = Platform.isMacOS
        ? kb.isMetaPressed
        : kb.isControlPressed;
    final mods = _currentModifiers();
    final logical = event.logicalKey;

    // Clipboard & browser shortcuts
    if (primaryMod) {
      if (logical == LogicalKeyboardKey.keyV) {
        unawaited(() async {
          final data = await Clipboard.getData(Clipboard.kTextPlain);
          final text = data?.text;
          if (text != null && text.isNotEmpty) {
            await widget.engine.insertText(text, fireAndForget: true);
          }
        }());
        return KeyEventResult.handled;
      }
      if (logical == LogicalKeyboardKey.keyC ||
          logical == LogicalKeyboardKey.keyX) {
        final cut = logical == LogicalKeyboardKey.keyX;
        unawaited(() async {
          final selected = await widget.engine.evaluateJavaScript(
            'window.getSelection ? window.getSelection().toString() : ""',
          );
          if (selected is String && selected.isNotEmpty) {
            await Clipboard.setData(ClipboardData(text: selected));
          }
          if (cut) {
            await _sendSpecialKey('Backspace', 'Backspace', 8);
          }
        }());
        return KeyEventResult.handled;
      }
      if (logical == LogicalKeyboardKey.keyA) {
        unawaited(
          _sendSpecialKey(
            'a',
            'KeyA',
            65,
            modifiers: mods,
            commands: const ['selectAll'],
          ),
        );
        return KeyEventResult.handled;
      }
      if (logical == LogicalKeyboardKey.keyR) {
        unawaited(widget.engine.reload());
        return KeyEventResult.handled;
      }
    }

    if (kb.isAltPressed && logical == LogicalKeyboardKey.arrowLeft) {
      unawaited(widget.engine.goBack());
      return KeyEventResult.handled;
    }
    if (kb.isAltPressed && logical == LogicalKeyboardKey.arrowRight) {
      unawaited(widget.engine.goForward());
      return KeyEventResult.handled;
    }

    // Special / editing / navigation keys
    final special = <(String key, String code, int vk)? Function()>[
      () => switch (logical) {
        LogicalKeyboardKey.enter ||
        LogicalKeyboardKey.numpadEnter => ('Enter', 'Enter', 13),
        LogicalKeyboardKey.backspace => ('Backspace', 'Backspace', 8),
        LogicalKeyboardKey.delete => ('Delete', 'Delete', 46),
        LogicalKeyboardKey.tab => ('Tab', 'Tab', 9),
        LogicalKeyboardKey.escape => ('Escape', 'Escape', 27),
        LogicalKeyboardKey.arrowUp => ('ArrowUp', 'ArrowUp', 38),
        LogicalKeyboardKey.arrowDown => ('ArrowDown', 'ArrowDown', 40),
        LogicalKeyboardKey.arrowLeft => ('ArrowLeft', 'ArrowLeft', 37),
        LogicalKeyboardKey.arrowRight => ('ArrowRight', 'ArrowRight', 39),
        LogicalKeyboardKey.home => ('Home', 'Home', 36),
        LogicalKeyboardKey.end => ('End', 'End', 35),
        LogicalKeyboardKey.pageUp => ('PageUp', 'PageUp', 33),
        LogicalKeyboardKey.pageDown => ('PageDown', 'PageDown', 34),
        LogicalKeyboardKey.space => (' ', 'Space', 32),
        _ => null,
      },
    ].first();

    if (special != null) {
      final isEnter =
          logical == LogicalKeyboardKey.enter ||
          logical == LogicalKeyboardKey.numpadEnter;
      final isSpace = logical == LogicalKeyboardKey.space;
      unawaited(
        _sendSpecialKey(
          special.$1,
          special.$2,
          special.$3,
          modifiers: mods,
          text: isEnter ? '\r' : (isSpace ? ' ' : null),
        ),
      );
      return KeyEventResult.handled;
    }

    // Let TextInputClient handle regular printable characters & OS IME cleanly
    // when attached; fallback to event.character if TextInput is unavailable.
    if (_textInputConnection == null || !_textInputConnection!.attached) {
      final ch = event.character;
      if (ch != null && ch.isNotEmpty && ch.codeUnitAt(0) >= 32) {
        unawaited(widget.engine.insertText(ch, fireAndForget: true));
        return KeyEventResult.handled;
      }
    }

    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (size.width >= 100 && size.height >= 100) {
          widget.engine.setViewportSize(
            size.width.round(),
            size.height.round(),
            deviceScaleFactor: dpr.clamp(1.0, 2.5),
          );
        }

        final image = _decodedImage;
        final frame = _latestFrame;

        return Focus(
          focusNode: _focusNode,
          skipTraversal: true,
          onKeyEvent: _handleKeyEvent,
          child: image == null
              ? ColoredBox(
                  color: colors.bgCanvas,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: colors.accentPrimary,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          widget.isStarting
                              ? l10n.browserTabStartingStatus
                              : (widget.currentUrl ??
                                    l10n.browserTabLoadingPage),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.mono(
                            colors.textMuted,
                            size: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : MouseRegion(
                  cursor: SystemMouseCursors.basic,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerHover: (ev) {
                      final mapped = _mapLocalToViewport(
                        ev.localPosition,
                        size,
                        frame,
                      );
                      if (mapped != null) {
                        _inputCoalescer.scheduleMove(
                          x: mapped.dx,
                          y: mapped.dy,
                          modifiers: _currentModifiers(),
                        );
                      }
                    },
                    onPointerDown: (ev) {
                      _lastPointerLocal = ev.localPosition;
                      _focusNode.requestFocus();
                      if (_focusNode.hasFocus) {
                        _openTextInput();
                      }
                      final mapped = _mapLocalToViewport(
                        ev.localPosition,
                        size,
                        frame,
                      );
                      if (mapped == null) return;
                      _inputCoalescer.flushMoveNow();
                      final now = DateTime.now();
                      if (_lastClickTime != null &&
                          _lastClickPos != null &&
                          now.difference(_lastClickTime!) <
                              const Duration(milliseconds: 420) &&
                          (ev.localPosition - _lastClickPos!).distance < 8) {
                        _clickStreak = (_clickStreak % 3) + 1;
                      } else {
                        _clickStreak = 1;
                      }
                      _lastClickTime = now;
                      _lastClickPos = ev.localPosition;
                      _pressedButton = _mouseButtonName(ev.buttons);

                      unawaited(
                        widget.engine.dispatchMouseEvent(
                          type: 'mousePressed',
                          x: mapped.dx,
                          y: mapped.dy,
                          button: _pressedButton,
                          buttons: ev.buttons,
                          clickCount: _clickStreak,
                          modifiers: _currentModifiers(),
                          fireAndForget: true,
                        ),
                      );
                    },
                    onPointerMove: (ev) {
                      final mapped = _mapLocalToViewport(
                        ev.localPosition,
                        size,
                        frame,
                      );
                      if (mapped == null) return;
                      _inputCoalescer.scheduleMove(
                        x: mapped.dx,
                        y: mapped.dy,
                        button: _mouseButtonName(ev.buttons),
                        buttons: ev.buttons,
                        modifiers: _currentModifiers(),
                      );
                    },
                    onPointerUp: (ev) {
                      final mapped = _mapLocalToViewport(
                        ev.localPosition,
                        size,
                        frame,
                      );
                      if (mapped == null) return;
                      _inputCoalescer.flushMoveNow();
                      unawaited(
                        widget.engine.dispatchMouseEvent(
                          type: 'mouseReleased',
                          x: mapped.dx,
                          y: mapped.dy,
                          button: _pressedButton,
                          buttons: 0,
                          clickCount: _clickStreak > 0 ? _clickStreak : 1,
                          modifiers: _currentModifiers(),
                          fireAndForget: true,
                        ),
                      );
                    },
                    onPointerSignal: (ev) {
                      if (ev is PointerScrollEvent) {
                        final mapped = _mapLocalToViewport(
                          ev.localPosition,
                          size,
                          frame,
                        );
                        if (mapped == null) return;
                        _inputCoalescer.scheduleWheel(
                          x: mapped.dx,
                          y: mapped.dy,
                          deltaX: ev.scrollDelta.dx,
                          deltaY: ev.scrollDelta.dy,
                          modifiers: _currentModifiers(),
                        );
                      }
                    },
                    child: ColoredBox(
                      color: colors.bgCanvas,
                      child: RepaintBoundary(
                        child: SizedBox.expand(
                          child: RawImage(
                            image: image,
                            fit: BoxFit.contain,
                            filterQuality: FilterQuality.medium,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
        );
      },
    );
  }
}

final class _AutocompleteRow extends StatefulWidget {
  const _AutocompleteRow({required this.entry, required this.onTap});

  final Map<String, Object?> entry;
  final VoidCallback onTap;

  @override
  State<_AutocompleteRow> createState() => _AutocompleteRowState();
}

final class _AutocompleteRowState extends State<_AutocompleteRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final kind = (widget.entry['kind'] as String?) ?? 'bookmark';
    final title = (widget.entry['title'] as String?) ?? '';
    final url = (widget.entry['url'] as String?) ?? '';

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          color: _hovered ? colors.bgHover : Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Row(
            children: [
              Icon(
                kind == 'history'
                    ? Icons.history_rounded
                    : Icons.bookmark_outline_rounded,
                size: 13,
                color: kind == 'history'
                    ? colors.textMuted
                    : colors.accentPrimary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title.isEmpty ? url : title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 11.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.mono(
                        colors.textMuted,
                        size: 10,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
