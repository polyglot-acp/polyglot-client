import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/platform_browser.dart';
import '../../../services/app_settings.dart';
import '../../../services/built_in_browser_service.dart';
import '../../../services/web_chip_actions.dart';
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

/// Presents an Aerospace interactive preview & site-contextual hot-path popover
/// for a website chip, loading authenticated live metadata via [WebChipLiveService].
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
      const cardWidth = 428.0;
      const estimatedHeight = 276.0;

      double left = (media.width - cardWidth) / 2;
      double top = (media.height - estimatedHeight) / 2;
      if (anchorOffset != null && anchorSize != null) {
        left = anchorOffset.dx.clamp(
          16.0,
          (media.width - cardWidth - 16).clamp(16.0, media.width),
        );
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
/// Layout discipline:
/// - Quiet utility icon buttons (`Copy URL`, `Open External`, `Refresh`, `Close`)
///   live cleanly in the top header strip.
/// - The bottom footer is a single calm row tailored to the target website's
///   hot paths (e.g. GitHub PR `Files / Checks / Checkout`, GitLab MR
///   `Diffs / Pipelines / Project`, Linear `ENG-412 / Branch / Ask Agent`,
///   pub.dev `pub add / Changelog / API Docs`, arXiv `PDF / HTML / Copy Cite`).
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
  String? _copiedActionId;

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

  Future<void> _copy(String actionId, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _copiedActionId = actionId);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    if (mounted && _copiedActionId == actionId) {
      setState(() => _copiedActionId = null);
    }
  }

  Future<void> _openTargetUrl(String targetUrl) async {
    final useBuiltIn = widget.settingsService.settings.builtInBrowserEnabled;
    if (useBuiltIn) {
      final brightness = Theme.of(context).brightness;
      await widget.browserService.openUrl(targetUrl, brightness: brightness);
    } else {
      await PlatformBrowser.openUrl(targetUrl);
    }
    if (mounted) widget.onClose?.call();
  }

  Future<void> _runQuickAction(WebChipQuickAction action) async {
    switch (action.kind) {
      case WebChipActionKind.openUrl:
        await _openTargetUrl(action.payload);
      case WebChipActionKind.copyText:
        await _copy(action.id, action.payload);
      case WebChipActionKind.askAgent:
        if (widget.onInsertIntoComposer != null) {
          widget.onInsertIntoComposer!(action.payload);
          widget.onClose?.call();
        } else {
          await _copy(action.id, action.payload);
        }
    }
  }

  List<WebChipQuickAction> _resolveActions(Uri? uri) {
    final liveActions = _info?.actions;
    final raw = (liveActions != null && liveActions.isNotEmpty)
        ? liveActions
        : (uri != null
              ? WebChipSiteActionsRegistry.shared.resolve(
                  uri,
                  title: _info?.title ?? widget.descriptor?.label,
                )
              : const <WebChipQuickAction>[]);
    return raw
        .where(
          (a) =>
              a.kind != WebChipActionKind.askAgent ||
              widget.onInsertIntoComposer != null,
        )
        .take(3)
        .toList(growable: false);
  }

  static IconData _iconForAction(WebChipActionIcon icon) => switch (icon) {
    WebChipActionIcon.open => Icons.web_rounded,
    WebChipActionIcon.diff => Icons.difference_outlined,
    WebChipActionIcon.checks => Icons.fact_check_outlined,
    WebChipActionIcon.pipelines => Icons.account_tree_outlined,
    WebChipActionIcon.repo => Icons.folder_outlined,
    WebChipActionIcon.issues => Icons.adjust_rounded,
    WebChipActionIcon.docs => Icons.description_outlined,
    WebChipActionIcon.pdf => Icons.picture_as_pdf_outlined,
    WebChipActionIcon.copy => PolyglotIcons.copy,
    WebChipActionIcon.terminal => Icons.terminal_rounded,
    WebChipActionIcon.branch => Icons.fork_right_rounded,
    WebChipActionIcon.play => Icons.play_arrow_rounded,
    WebChipActionIcon.sparkle => Icons.auto_awesome_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final d = widget.descriptor;
    final info = _info;
    final uri = Uri.tryParse(widget.url);
    final hasSession = uri != null && widget.browserService.hasSessionForUri(uri);
    final siteActions = _resolveActions(uri);
    final builtInEnabled = widget.settingsService.settings.builtInBrowserEnabled;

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
          // Header strip (identity + status pill + quiet utility icons)
          Container(
            padding: const EdgeInsets.fromLTRB(13, 10, 8, 9),
            color: colors.bgElevated,
            child: Row(
              children: [
                WebChipIcon(
                  urlOrHost: widget.url,
                  brandIconId: d?.brandIconId,
                  size: 15.5,
                  iconPreference: widget.iconPreference,
                  fallbackColor: colors.textMuted,
                ),
                const SizedBox(width: 7),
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
                  icon: _copiedActionId == '__url'
                      ? PolyglotIcons.check
                      : PolyglotIcons.copy,
                  color: _copiedActionId == '__url' ? colors.statusOk : null,
                  tooltip: _copiedActionId == '__url' ? 'Copied URL' : 'Copy URL',
                  onTap: () => _copy('__url', widget.url),
                ),
                _IconAction(
                  icon: Icons.north_east_rounded,
                  tooltip: 'Open in system browser',
                  onTap: () {
                    unawaited(PlatformBrowser.openUrl(widget.url));
                    widget.onClose?.call();
                  },
                ),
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
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 11),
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
                    const SizedBox(height: 7),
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
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final m in info.metrics)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2.5,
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
                    const SizedBox(height: 9),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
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
                            size: 14,
                            color: colors.accentPrimary,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              info.botChallenge
                                  ? 'Complete verification in Built-in Browser.'
                                  : 'Sign in once in Built-in Browser for live details.',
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
                            onTap: () => _openTargetUrl(widget.url),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 9),
                  // Subtle auth provenance & URL footer line
                  Row(
                    children: [
                      Icon(
                        info.authenticated
                            ? Icons.verified_user_outlined
                            : Icons.public_rounded,
                        size: 11.5,
                        color: info.authenticated
                            ? colors.statusOk
                            : colors.textMuted,
                      ),
                      const SizedBox(width: 4.5),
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
          // Calm single-row site-contextual hot-path bar
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            color: colors.bgSubtle.withValues(alpha: 0.65),
            child: Row(
              children: [
                _ActionChip(
                  label: 'Open',
                  tooltip: builtInEnabled
                      ? 'Open in Polyglot Built-in Browser'
                      : 'Open in system browser',
                  icon: builtInEnabled
                      ? Icons.web_rounded
                      : Icons.north_east_rounded,
                  primary: true,
                  onTap: () => _openTargetUrl(widget.url),
                ),
                if (siteActions.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 7),
                    child: Container(
                      width: 1,
                      height: 14,
                      color: colors.borderSubtle,
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (var i = 0; i < siteActions.length; i++) ...[
                            if (i > 0) const SizedBox(width: 6),
                            Builder(
                              builder: (_) {
                                final action = siteActions[i];
                                final isCopied = _copiedActionId == action.id;
                                return _ActionChip(
                                  label: isCopied ? 'Copied' : action.label,
                                  tooltip: action.tooltip,
                                  icon: isCopied
                                      ? PolyglotIcons.check
                                      : _iconForAction(action.icon),
                                  quiet: true,
                                  accentTint: isCopied ? colors.statusOk : null,
                                  onTap: () => _runQuickAction(action),
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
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
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final Color? color;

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
          child: Icon(icon, size: 13.5, color: color ?? colors.textMuted),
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
    this.tooltip,
    this.primary = false,
    this.quiet = false,
    this.accentTint,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;
  final bool primary;
  final bool quiet;
  final Color? accentTint;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final fg = primary
        ? Colors.white
        : (accentTint ?? (quiet ? colors.textSecondary : colors.textPrimary));
    final chip = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: primary ? 9.5 : 8,
          vertical: 4.5,
        ),
        decoration: BoxDecoration(
          color: primary
              ? colors.accentPrimary
              : (quiet ? colors.bgCanvas.withValues(alpha: 0.72) : colors.bgCanvas),
          borderRadius: BorderRadius.circular(6),
          border: primary
              ? null
              : Border.all(
                  color: colors.borderSubtle.withValues(alpha: quiet ? 0.75 : 1),
                ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: fg),
            const SizedBox(width: 4.5),
            Text(
              label,
              style: PolyglotTypography.uiLabel(
                fg,
                size: 11,
                weight: primary ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
    if (tooltip == null || tooltip!.isEmpty) return chip;
    return Tooltip(message: tooltip!, child: chip);
  }
}
