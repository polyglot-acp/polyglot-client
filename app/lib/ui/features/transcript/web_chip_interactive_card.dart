import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/platform_browser.dart';
import '../../../services/app_settings.dart';
import '../../../services/built_in_browser_service.dart';
import '../../../services/web_chip_live_service.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/web_chip_brand_icons.dart';
import '../../design/web_chip_presets.dart';

/// Inherited scope exposing live interactive website chip enrichment,
/// Polyglot's built-in browser service, and optional composer-insert hooks
/// anywhere in the transcript, preview pane, or search SOURCES cards.
final class WebChipLiveScope extends InheritedWidget {
  const WebChipLiveScope({
    super.key,
    required this.liveService,
    required this.browserService,
    required this.settingsService,
    this.onInsertIntoComposer,
    required super.child,
  });

  final WebChipLiveService liveService;
  final BuiltInBrowserService browserService;
  final SettingsService settingsService;
  final ValueChanged<String>? onInsertIntoComposer;

  static WebChipLiveScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WebChipLiveScope>();

  @override
  bool updateShouldNotify(covariant WebChipLiveScope oldWidget) =>
      !identical(liveService, oldWidget.liveService) ||
      !identical(browserService, oldWidget.browserService) ||
      !identical(settingsService, oldWidget.settingsService);
}

/// Handles tapping a website chip across Markdown views and search SOURCES:
/// - If Interactive Website Chips are enabled (`M4-I` Phase 2) and
///   [WebChipLiveScope] is mounted (and Ctrl/⌘ is NOT held), opens the rich
///   anchored [WebChipInteractiveCard] popover.
/// - Otherwise opens directly in Built-in Browser (if preferred) or OS browser.
void handleWebsiteChipTap(
  BuildContext context, {
  required String url,
  WebChipDescriptor? descriptor,
  WebChipIconPreference iconPreference = WebChipIconPreference.liveFaviconFirst,
}) {
  final scope = WebChipLiveScope.maybeOf(context);
  final modifierHeld =
      HardwareKeyboard.instance.isControlPressed ||
      HardwareKeyboard.instance.isMetaPressed;

  if (scope != null &&
      !modifierHeld &&
      scope.settingsService.settings.interactiveWebChipsEnabled) {
    unawaited(
      showWebChipInteractivePopover(
        context,
        url: url,
        descriptor: descriptor,
        iconPreference: iconPreference,
        scope: scope,
      ),
    );
    return;
  }

  if (scope != null &&
      scope.settingsService.settings.builtInBrowserEnabled &&
      scope.settingsService.settings.openWebLinksInBuiltInBrowser) {
    final brightness = Theme.of(context).brightness;
    unawaited(scope.browserService.openUrl(url, brightness: brightness));
    return;
  }

  unawaited(PlatformBrowser.openUrl(url));
}

/// Presents an Aerospace interactive preview & quick-action dialog/popover for
/// a website chip, loading authenticated live metadata via [WebChipLiveService].
Future<void> showWebChipInteractivePopover(
  BuildContext context, {
  required String url,
  required WebChipLiveScope scope,
  WebChipDescriptor? descriptor,
  WebChipIconPreference iconPreference = WebChipIconPreference.liveFaviconFirst,
}) {
  final renderBox = context.findRenderObject() as RenderBox?;
  Offset? anchorOffset;
  Size? anchorSize;
  if (renderBox != null && renderBox.hasSize) {
    anchorOffset = renderBox.localToGlobal(Offset.zero);
    anchorSize = renderBox.size;
  }

  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close website chip card',
    barrierColor: Colors.black.withValues(alpha: 0.14),
    transitionDuration: PolyglotMotion.fast(context),
    pageBuilder: (dialogCtx, _, _) {
      final media = MediaQuery.sizeOf(dialogCtx);
      const cardWidth = 420.0;
      const estimatedHeight = 290.0;

      double left = (media.width - cardWidth) / 2;
      double top = (media.height - estimatedHeight) / 2;
      if (anchorOffset != null && anchorSize != null) {
        left = anchorOffset.dx.clamp(16.0, (media.width - cardWidth - 16).clamp(16.0, media.width));
        final below = anchorOffset.dy + anchorSize.height + 8;
        if (below + estimatedHeight <= media.height - 16) {
          top = below;
        } else {
          top = (anchorOffset.dy - estimatedHeight - 8).clamp(
            16.0,
            (media.height - estimatedHeight - 16).clamp(16.0, media.height),
          );
        }
      }

      return Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            width: cardWidth,
            child: Material(
              color: Colors.transparent,
              child: WebChipInteractiveCard(
                url: url,
                descriptor: descriptor,
                iconPreference: iconPreference,
                liveService: scope.liveService,
                browserService: scope.browserService,
                settingsService: scope.settingsService,
                onInsertIntoComposer: scope.onInsertIntoComposer,
                onClose: () => Navigator.of(dialogCtx).pop(),
              ),
            ),
          ),
        ],
      );
    },
    transitionBuilder: (_, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: PolyglotMotion.easeOut,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
          alignment: Alignment.topLeft,
          child: child,
        ),
      );
    },
  );
}

/// Interactive rich preview card for a website chip (`M4-I` Phase 2).
///
/// Renders live basic info fetched via Polyglot's built-in browser session
/// cookies (or opt-in local CLI / public APIs), shows auth provenance, prompts
/// 1-click Built-in Browser sign-in when unauthenticated, and exposes quick
/// interactive actions (`Built-in Browser`, `External`, `Copy Link`, `Copy MD`,
/// `Ask Agent`, `Refresh`).
final class WebChipInteractiveCard extends StatefulWidget {
  const WebChipInteractiveCard({
    super.key,
    required this.url,
    required this.liveService,
    required this.browserService,
    required this.settingsService,
    this.descriptor,
    this.iconPreference = WebChipIconPreference.liveFaviconFirst,
    this.onInsertIntoComposer,
    this.onClose,
  });

  final String url;
  final WebChipDescriptor? descriptor;
  final WebChipIconPreference iconPreference;
  final WebChipLiveService liveService;
  final BuiltInBrowserService browserService;
  final SettingsService settingsService;
  final ValueChanged<String>? onInsertIntoComposer;
  final VoidCallback? onClose;

  @override
  State<WebChipInteractiveCard> createState() => _WebChipInteractiveCardState();
}

final class _WebChipInteractiveCardState extends State<WebChipInteractiveCard> {
  WebChipLiveInfo? _info;
  bool _loading = true;
  String? _copiedKind;

  @override
  void initState() {
    super.initState();
    widget.browserService.addListener(_onBrowserChanged);
    _load(forceRefresh: false);
  }

  @override
  void dispose() {
    widget.browserService.removeListener(_onBrowserChanged);
    super.dispose();
  }

  void _onBrowserChanged() {
    if (!mounted) return;
    final uri = Uri.tryParse(widget.url);
    if (uri != null &&
        _info?.requiresSignIn == true &&
        widget.browserService.hasSessionForUri(uri)) {
      _load(forceRefresh: true);
    }
  }

  Future<void> _load({required bool forceRefresh}) async {
    final cached = forceRefresh ? null : widget.liveService.cachedFor(widget.url);
    if (cached != null) {
      setState(() {
        _info = cached;
        _loading = false;
      });
      return;
    }
    setState(() => _loading = true);
    final resolved = await widget.liveService.resolveLiveInfo(
      widget.url,
      forceRefresh: forceRefresh,
    );
    if (!mounted) return;
    setState(() {
      _info = resolved;
      _loading = false;
    });
  }

  Future<void> _copy(String kind, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _copiedKind = kind);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    if (mounted && _copiedKind == kind) {
      setState(() => _copiedKind = null);
    }
  }

  Future<void> _openInBuiltInBrowser() async {
    final brightness = Theme.of(context).brightness;
    await widget.browserService.openUrl(widget.url, brightness: brightness);
    if (mounted) widget.onClose?.call();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final d = widget.descriptor;
    final info = _info;
    final uri = Uri.tryParse(widget.url);
    final hasSession = uri != null && widget.browserService.hasSessionForUri(uri);

    return Container(
      key: const ValueKey<String>('web-chip-interactive-card'),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.borderStrong),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.16),
            offset: const Offset(0, 12),
            blurRadius: 28,
            spreadRadius: -4,
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header strip
          Container(
            padding: const EdgeInsets.fromLTRB(14, 11, 10, 10),
            color: colors.bgElevated,
            child: Row(
              children: [
                WebChipIcon(
                  urlOrHost: widget.url,
                  brandIconId: d?.brandIconId,
                  size: 16,
                  iconPreference: widget.iconPreference,
                  fallbackColor: colors.textMuted,
                ),
                const SizedBox(width: 8),
                if (d?.kindBadge != null) ...[
                  _SmallPill(
                    text: d!.kindBadge!,
                    bg: colors.bgAccentSubtle,
                    fg: colors.accentPrimary,
                  ),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Text(
                    d?.siteName ?? (uri?.host ?? widget.url),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      colors.textSecondary,
                      size: 12,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                if (info?.statusLabel != null && !_loading) ...[
                  const SizedBox(width: 6),
                  _statusPill(colors, isDark, info!.statusLabel!, info.statusTone),
                ],
                const SizedBox(width: 4),
                _IconAction(
                  icon: Icons.refresh_rounded,
                  tooltip: 'Refresh live info',
                  onTap: () => _load(forceRefresh: true),
                ),
                if (widget.onClose != null)
                  _IconAction(
                    icon: PolyglotIcons.close,
                    tooltip: 'Close',
                    onTap: widget.onClose!,
                  ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: colors.borderSubtle),
          // Body
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_loading) ...[
                  Row(
                    children: [
                      SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.8,
                          color: colors.accentPrimary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        hasSession
                            ? 'Fetching live details with built-in browser session…'
                            : 'Fetching live preview…',
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 11.5,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    d?.label ?? widget.url,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.mono(
                      colors.textSecondary,
                      size: 11,
                    ),
                  ),
                ] else if (info != null) ...[
                  Text(
                    info.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 13.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                  if (info.subtitle != null || info.author != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      [
                        if (info.subtitle != null) info.subtitle!,
                        if (info.author != null) info.author!,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.mono(
                        colors.textMuted,
                        size: 10.5,
                      ),
                    ),
                  ],
                  if (info.excerpt != null && info.excerpt!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      info.excerpt!,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 12,
                      ),
                    ),
                  ],
                  if (info.metrics.isNotEmpty) ...[
                    const SizedBox(height: 9),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final m in info.metrics)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: colors.bgSubtle,
                              borderRadius: BorderRadius.circular(5),
                              border: Border.all(
                                color: colors.borderSubtle.withValues(alpha: 0.7),
                              ),
                            ),
                            child: Text(
                              '${m.label}: ${m.value}',
                              style: PolyglotTypography.monoBadge(
                                colors.textSecondary,
                                size: 10,
                                weight: FontWeight.w500,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                  if (info.requiresSignIn || info.botChallenge) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: colors.bgAccentSubtle.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: colors.accentPrimary.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.lock_open_rounded,
                            size: 15,
                            color: colors.accentPrimary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              info.botChallenge
                                  ? 'Complete verification in Built-in Browser.'
                                  : 'Sign in once in Built-in Browser to load private details.',
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 11.5,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _ActionChip(
                            label: 'Sign in',
                            icon: Icons.open_in_browser_rounded,
                            primary: true,
                            onTap: _openInBuiltInBrowser,
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 9),
                  // Auth provenance & URL bar
                  Row(
                    children: [
                      Icon(
                        info.authenticated
                            ? Icons.verified_user_outlined
                            : Icons.public_rounded,
                        size: 12,
                        color: info.authenticated
                            ? colors.statusOk
                            : colors.textMuted,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        info.authSourceLabel ??
                            (info.authenticated ? 'Built-in Browser' : 'Public'),
                        style: PolyglotTypography.monoBadge(
                          info.authenticated ? colors.statusOk : colors.textMuted,
                          size: 9.5,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          widget.url,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: PolyglotTypography.mono(
                            colors.textMuted,
                            size: 9.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: colors.borderSubtle),
          // Quick Action Bar
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 9),
            color: colors.bgSubtle.withValues(alpha: 0.65),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (widget.settingsService.settings.builtInBrowserEnabled)
                  _ActionChip(
                    label: 'Built-in Browser',
                    icon: Icons.web_rounded,
                    primary: true,
                    onTap: _openInBuiltInBrowser,
                  ),
                _ActionChip(
                  label: 'External',
                  icon: Icons.north_east_rounded,
                  onTap: () {
                    unawaited(PlatformBrowser.openUrl(widget.url));
                    widget.onClose?.call();
                  },
                ),
                _ActionChip(
                  label: _copiedKind == 'url' ? 'Copied' : 'Copy URL',
                  icon: _copiedKind == 'url'
                      ? PolyglotIcons.check
                      : PolyglotIcons.copy,
                  onTap: () => _copy('url', widget.url),
                ),
                _ActionChip(
                  label: _copiedKind == 'md' ? 'Copied MD' : 'Copy MD',
                  icon: Icons.code_rounded,
                  onTap: () {
                    final title = info?.title ?? d?.label ?? widget.url;
                    _copy('md', '[$title](${widget.url})');
                  },
                ),
                if (widget.onInsertIntoComposer != null)
                  _ActionChip(
                    label: 'Ask Agent',
                    icon: Icons.auto_awesome_rounded,
                    onTap: () {
                      final title = info?.title ?? d?.label ?? widget.url;
                      widget.onInsertIntoComposer!('[$title](${widget.url}) ');
                      widget.onClose?.call();
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusPill(
    PolyglotColors colors,
    bool isDark,
    String label,
    WebChipLiveTone tone,
  ) {
    final fg = switch (tone) {
      WebChipLiveTone.ok => colors.statusOk,
      WebChipLiveTone.warn =>
        isDark ? const Color(0xFFF59E0B) : const Color(0xFFD97706),
      WebChipLiveTone.danger => colors.statusDanger,
      WebChipLiveTone.info => colors.accentPrimary,
      WebChipLiveTone.neutral => colors.textMuted,
    };
    return _SmallPill(text: label, bg: fg.withValues(alpha: 0.14), fg: fg);
  }
}

final class _SmallPill extends StatelessWidget {
  const _SmallPill({required this.text, required this.bg, required this.fg});

  final String text;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(
      text,
      style: PolyglotTypography.monoBadge(fg, size: 9.5, weight: FontWeight.w600),
    ),
  );
}

final class _IconAction extends StatelessWidget {
  const _IconAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(5),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(icon, size: 14, color: colors.textMuted),
        ),
      ),
    );
  }
}

final class _ActionChip extends StatelessWidget {
  const _ActionChip({
    required this.label,
    required this.icon,
    required this.onTap,
    this.primary = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4.5),
        decoration: BoxDecoration(
          color: primary ? colors.accentPrimary : colors.bgCanvas,
          borderRadius: BorderRadius.circular(6),
          border: primary ? null : Border.all(color: colors.borderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 12,
              color: primary ? Colors.white : colors.textSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: PolyglotTypography.uiLabel(
                primary ? Colors.white : colors.textPrimary,
                size: 11,
                weight: primary ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
