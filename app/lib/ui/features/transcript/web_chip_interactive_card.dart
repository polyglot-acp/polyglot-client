import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/platform_browser.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/built_in_browser_service.dart';
import '../../../services/web_chip_actions.dart';
import '../../../services/web_chip_css_extractor.dart';
import '../../../services/web_chip_live_service.dart';
import '../../../services/web_chip_yaml_plugin.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/web_chip_brand_icons.dart';
import '../../design/web_chip_presets.dart';
import '../../design/web_chip_site_theme.dart';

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

/// Inherited progressive-disclosure host mounted around a Markdown message body
/// so clicking any inline website chip or web link expands/collapses its full
/// site-native [WebChipInteractiveCard] **inline** beneath the message (collapsed
/// by default for zero eager network fetches & zero transcript bloat).
final class WebChipInlineHostScope extends InheritedWidget {
  const WebChipInlineHostScope({
    super.key,
    required this.expandedUrls,
    required this.onToggle,
    required super.child,
  });

  final Set<String> expandedUrls;
  final void Function(
    String url, {
    WebChipDescriptor? descriptor,
    WebChipIconPreference iconPreference,
    String? slotKey,
  })
  onToggle;

  bool isExpanded(String url, {String? slotKey}) {
    final key = (slotKey ?? url).trim();
    return expandedUrls.contains(key);
  }

  static WebChipInlineHostScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WebChipInlineHostScope>();

  @override
  bool updateShouldNotify(covariant WebChipInlineHostScope oldWidget) =>
      !setEquals(expandedUrls, oldWidget.expandedUrls);
}

/// Progressive-disclosure container rendering inline website chips collapsed by
/// default and smoothly unfolding their full site-native [WebChipInteractiveCard]
/// directly beneath the message content when tapped.
final class WebChipInlineHost extends StatefulWidget {
  const WebChipInlineHost({
    super.key,
    required this.builder,
    this.renderCardsAtBottom = false,
  });

  final WidgetBuilder builder;

  /// When `false` (default), expanded cards unfold directly beneath each
  /// originating chip/link via [WebChipInlineCardSlot]. Set `true` only for
  /// hosts without inline card slots.
  final bool renderCardsAtBottom;

  @override
  State<WebChipInlineHost> createState() => _WebChipInlineHostState();
}

final class _WebChipInlineHostState extends State<WebChipInlineHost> {
  final List<
    ({
      String key,
      String url,
      WebChipDescriptor? descriptor,
      WebChipIconPreference iconPreference,
    })
  >
  _expanded = [];
  Set<String> _expandedUrlSet = const <String>{};

  void _toggle(
    String rawUrl, {
    WebChipDescriptor? descriptor,
    WebChipIconPreference iconPreference = WebChipIconPreference.liveFaviconFirst,
    String? slotKey,
  }) {
    final url = rawUrl.trim();
    final key = (slotKey ?? url).trim();
    if (key.isEmpty || url.isEmpty) return;
    setState(() {
      final existingIdx = _expanded.indexWhere((e) => e.key == key);
      if (existingIdx >= 0) {
        _expanded.removeAt(existingIdx);
      } else {
        _expanded.add((
          key: key,
          url: url,
          descriptor: descriptor,
          iconPreference: iconPreference,
        ));
      }
      _expandedUrlSet = <String>{for (final e in _expanded) e.key};
    });
  }

  void _collapse(String keyOrUrl) {
    final key = keyOrUrl.trim();
    if (!_expandedUrlSet.contains(key)) return;
    setState(() {
      _expanded.removeWhere((e) => e.key == key);
      _expandedUrlSet = <String>{for (final e in _expanded) e.key};
    });
  }

  @override
  Widget build(BuildContext context) {
    final liveScope = WebChipLiveScope.maybeOf(context);
    final child = WebChipInlineHostScope(
      expandedUrls: _expandedUrlSet,
      onToggle: _toggle,
      child: Builder(builder: widget.builder),
    );
    if (!widget.renderCardsAtBottom ||
        _expanded.isEmpty ||
        liveScope == null) {
      return child;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        child,
        SelectionContainer.disabled(
          child: AnimatedSize(
            duration: PolyglotMotion.fast(context),
            curve: PolyglotMotion.easeOut,
            alignment: Alignment.topLeft,
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final entry in _expanded)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 448),
                      child: WebChipInteractiveCard(
                        key: ValueKey<String>(
                          'inline-web-chip-card:${entry.url}',
                        ),
                        url: entry.url,
                        descriptor: entry.descriptor,
                        iconPreference: entry.iconPreference,
                        liveService: liveScope.liveService,
                        browserService: liveScope.browserService,
                        settingsService: liveScope.settingsService,
                        onInsertIntoComposer: liveScope.onInsertIntoComposer,
                        onClose: () => _collapse(entry.key),
                        isInlineExpanded: true,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Renders an expanded [WebChipInteractiveCard] directly beneath its
/// originating inline chip or titled link inside a `WidgetSpan` when that URL
/// is expanded in the enclosing [WebChipInlineHostScope], animating both expand
/// and collapse smoothly while keeping collapsed cards unmounted for zero eager
/// network fetches.
final class WebChipInlineCardSlot extends StatefulWidget {
  const WebChipInlineCardSlot({
    super.key,
    required this.url,
    this.slotKey,
    this.descriptor,
    this.iconPreference = WebChipIconPreference.liveFaviconFirst,
  });

  final String url;
  final String? slotKey;
  final WebChipDescriptor? descriptor;
  final WebChipIconPreference iconPreference;

  @override
  State<WebChipInlineCardSlot> createState() => _WebChipInlineCardSlotState();
}

final class _WebChipInlineCardSlotState extends State<WebChipInlineCardSlot>
    with SingleTickerProviderStateMixin<WebChipInlineCardSlot> {
  late final AnimationController _controller;
  late final CurvedAnimation _sizeAnimation;
  late final CurvedAnimation _fadeAnimation;
  bool _initialized = false;
  bool _expanded = false;
  bool _mountedCard = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 160),
    )..addStatusListener(_handleAnimationStatus);
    _sizeAnimation = CurvedAnimation(
      parent: _controller,
      curve: PolyglotMotion.easeOut,
      reverseCurve: Curves.easeInCubic,
    );
    _fadeAnimation = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.12, 1.0, curve: Curves.easeOut),
      reverseCurve: const Interval(0.0, 0.85, curve: Curves.easeIn),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncExpansion(animate: _initialized);
    _initialized = true;
  }

  @override
  void didUpdateWidget(covariant WebChipInlineCardSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.slotKey != widget.slotKey) {
      _syncExpansion(animate: false);
    }
  }

  void _syncExpansion({required bool animate}) {
    final hostScope = WebChipInlineHostScope.maybeOf(context);
    final liveScope = WebChipLiveScope.maybeOf(context);
    final nextExpanded =
        hostScope != null &&
        liveScope != null &&
        hostScope.isExpanded(widget.url, slotKey: widget.slotKey);

    final forwardDuration = PolyglotMotion.normal(context);
    final reverseDuration = PolyglotMotion.fast(context);
    _controller.duration = forwardDuration;
    _controller.reverseDuration = reverseDuration;

    if (nextExpanded == _expanded && _initialized) return;
    _expanded = nextExpanded;

    if (nextExpanded) {
      _mountedCard = true;
      if (!animate || forwardDuration == Duration.zero) {
        _controller.value = 1.0;
      } else {
        unawaited(_controller.forward());
      }
    } else if (_mountedCard) {
      if (!animate || reverseDuration == Duration.zero) {
        _controller.value = 0.0;
        _mountedCard = false;
      } else {
        unawaited(_controller.reverse());
      }
    }
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !_expanded && _mountedCard) {
      if (mounted) {
        setState(() => _mountedCard = false);
      }
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleAnimationStatus);
    _fadeAnimation.dispose();
    _sizeAnimation.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hostScope = WebChipInlineHostScope.maybeOf(context);
    final liveScope = WebChipLiveScope.maybeOf(context);
    if (!_mountedCard || hostScope == null || liveScope == null) {
      return const SizedBox.shrink();
    }
    final card = Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 6),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 448),
        child: WebChipInteractiveCard(
          key: ValueKey<String>('inline-web-chip-card:${widget.url}'),
          url: widget.url,
          descriptor: widget.descriptor,
          iconPreference: widget.iconPreference,
          liveService: liveScope.liveService,
          browserService: liveScope.browserService,
          settingsService: liveScope.settingsService,
          onInsertIntoComposer: liveScope.onInsertIntoComposer,
          onClose: () => hostScope.onToggle(
            widget.url,
            descriptor: widget.descriptor,
            iconPreference: widget.iconPreference,
            slotKey: widget.slotKey,
          ),
          isInlineExpanded: true,
        ),
      ),
    );
    final animatedCard = ClipRect(
      child: SizeTransition(
        sizeFactor: _sizeAnimation,
        alignment: Alignment.topCenter,
        child: FadeTransition(opacity: _fadeAnimation, child: card),
      ),
    );
    return SelectionContainer.disabled(
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          if (constraints.hasBoundedWidth) {
            return SizedBox(
              width: constraints.maxWidth,
              child: Align(alignment: Alignment.centerLeft, child: animatedCard),
            );
          }
          return animatedCard;
        },
      ),
    );
  }
}

/// Handles tapping a website chip across Markdown views and search SOURCES:
/// - If Interactive Website Chips are enabled (`M4-I` Phase 2) and
///   [WebChipLiveScope] is mounted (and Ctrl/⌘ is NOT held):
///   - Inside a [WebChipInlineHost] (Markdown messages/previews), toggles the
///     full site-native [WebChipInteractiveCard] **inline** (progressive
///     disclosure, collapsed by default).
///   - Outside an inline host (e.g. search SOURCES strip), opens the anchored
///     popover card.
/// - Otherwise opens directly in Built-in Browser (if preferred) or OS browser.
void handleWebsiteChipTap(
  BuildContext context, {
  required String url,
  WebChipDescriptor? descriptor,
  WebChipIconPreference iconPreference = WebChipIconPreference.liveFaviconFirst,
  String? slotKey,
}) {
  final scope = WebChipLiveScope.maybeOf(context);
  final modifierHeld =
      HardwareKeyboard.instance.isControlPressed ||
      HardwareKeyboard.instance.isMetaPressed;

  if (scope != null &&
      !modifierHeld &&
      scope.settingsService.settings.interactiveWebChipsEnabled) {
    final inlineHost = WebChipInlineHostScope.maybeOf(context);
    if (inlineHost != null) {
      inlineHost.onToggle(
        url,
        descriptor: descriptor,
        iconPreference: iconPreference,
        slotKey: slotKey,
      );
      return;
    }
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

/// Presents a flat, border-defined, site-native interactive preview & hot-path
/// popover for a website chip, loading authenticated live metadata via
/// [WebChipLiveService].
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
    barrierLabel: context.l10n.commonClose,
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
              elevation: 0,
              shadowColor: Colors.transparent,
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
/// Design discipline:
/// - **Zero drop shadows**: flat, crisp 1px border hierarchy.
/// - **Site-native styling**: resolves authentic CSS-reproduced themes via
///   [WebChipSiteThemeRegistry] (calibrated from live production stylesheets for
///   major sites + live CSS token extraction for arbitrary/custom domains).
/// - **Single-row contextual hot-path bar**: primary `Open` button + up to 3
///   site-specific workflow shortcuts; quiet utility icons live in the header.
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
    this.isInlineExpanded = false,
  });

  final String url;
  final WebChipDescriptor? descriptor;
  final WebChipIconPreference iconPreference;
  final WebChipLiveService liveService;
  final BuiltInBrowserService browserService;
  final SettingsService settingsService;
  final ValueChanged<String>? onInsertIntoComposer;
  final VoidCallback? onClose;

  /// True when rendered inline via progressive disclosure inside a message
  /// (shows a collapse chevron and stays open across quick-action taps).
  final bool isInlineExpanded;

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
    if (!mounted || _loading) return;
    final uri = Uri.tryParse(widget.url);
    if (uri != null &&
        (_info?.requiresSignIn == true || _info?.authenticated == false) &&
        widget.browserService.hasSessionForUri(uri)) {
      unawaited(_load(forceRefresh: true));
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
    if (mounted && !widget.isInlineExpanded) widget.onClose?.call();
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
          if (!widget.isInlineExpanded) widget.onClose?.call();
        } else {
          await _copy(action.id, action.payload);
        }
    }
  }

  String? _effectivePluginId(Uri? uri, WebChipDescriptor? descriptor) =>
      descriptor?.basePresetId ??
      descriptor?.pluginId ??
      (uri != null
          ? widget.settingsService.settings.resolveAliasedWebChipPresetId(uri)
          : null);

  List<WebChipQuickAction> _resolveActions(
    Uri? uri,
    WebChipDescriptor? descriptor,
  ) {
    final liveActions = _info?.actions;
    final raw = uri != null
        ? WebChipSiteActionsRegistry.shared.resolve(
            uri,
            title: _info?.title ?? descriptor?.label,
            presetId: _effectivePluginId(uri, descriptor),
            liveActions: liveActions,
          )
        : (liveActions ?? const <WebChipQuickAction>[]);
    return raw
        .where(
          (a) =>
              a.kind != WebChipActionKind.askAgent ||
              widget.onInsertIntoComposer != null,
        )
        .take(5)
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
    WebChipActionIcon.link => Icons.link_rounded,
    WebChipActionIcon.code => Icons.code_rounded,
    WebChipActionIcon.star => Icons.star_outline_rounded,
    WebChipActionIcon.bolt => Icons.bolt_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final appColors = context.colors;
    final isDark = context.isDark;
    final registry = WebChipRegistryScope.of(context);
    final uri = Uri.tryParse(widget.url);
    final d = (uri != null ? registry.resolve(uri) : null) ?? widget.descriptor;
    final info = _info;
    final hasSession = uri != null && widget.browserService.hasSessionForUri(uri);
    final siteActions = _resolveActions(uri, d);
    final builtInEnabled = widget.settingsService.settings.builtInBrowserEnabled;

    final effectivePluginId = _effectivePluginId(uri, d);
    final theme = WebChipSiteThemeRegistry.shared.resolve(
      uri: uri,
      isDark: isDark,
      appColors: appColors,
      pluginId: effectivePluginId,
      statusLabel: info?.statusLabel,
      extractedCss: info?.extractedCss,
    );

    final hasLeftRail =
        theme.accentShape == WebChipCardAccentShape.leftRail &&
        theme.accentColors.isNotEmpty;
    final hasTopBar =
        theme.accentShape == WebChipCardAccentShape.topBar &&
        theme.accentColors.isNotEmpty;

    final contentColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasTopBar)
          _buildAccentStrip(
            theme.accentColors,
            horizontal: true,
            thickness: theme.accentThickness,
          ),
        // Header strip (site chrome + identity + status pill + quiet utilities)
        Container(
          padding: const EdgeInsets.fromLTRB(13, 9.5, 8, 9),
          decoration: BoxDecoration(
            color: theme.headerGradient == null ? theme.headerBg : null,
            gradient: theme.headerGradient,
          ),
          child: Row(
            children: [
              WebChipIcon(
                urlOrHost: widget.url,
                brandIconId: d?.brandIconId,
                customIconSvg: d?.customIconSvgForBrightness(
                  isDark: context.isDark,
                ),
                preserveCustomIconColors:
                    d?.preserveCustomIconColorsForBrightness(
                      isDark: context.isDark,
                    ) ??
                    false,
                size: 15.5,
                iconPreference: widget.iconPreference,
                fallbackColor: theme.headerMuted,
                overrideColor: theme.headerIconColor,
              ),
              const SizedBox(width: 7),
              if (d?.kindBadge != null &&
                  d!.kindBadge!.trim().toLowerCase() !=
                      d.siteName.trim().toLowerCase()) ...[
                _SmallPill(
                  text: d.kindBadge!,
                  bg: theme.badgeBg,
                  fg: theme.badgeFg,
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  d?.siteName ?? (uri?.host ?? widget.url),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    theme.headerText,
                    size: 12,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              if (info?.statusLabel != null &&
                  !_loading &&
                  info!.statusLabel!.trim().toLowerCase() !=
                      d?.kindBadge?.trim().toLowerCase()) ...[
                const SizedBox(width: 6),
                _statusPill(theme, info.statusLabel!, info.statusTone),
              ],
              const SizedBox(width: 4),
              _IconAction(
                icon: _copiedActionId == '__url'
                    ? PolyglotIcons.check
                    : PolyglotIcons.copy,
                color: _copiedActionId == '__url'
                    ? theme.statusOkFg
                    : theme.headerMuted,
                tooltip: _copiedActionId == '__url'
                    ? l10n.webChipCopiedUrlTooltip
                    : l10n.webChipCopyUrlTooltip,
                onTap: () => _copy('__url', widget.url),
              ),
              _IconAction(
                icon: Icons.north_east_rounded,
                color: theme.headerMuted,
                tooltip: l10n.browserTabOpenSystemTooltip,
                onTap: () {
                  unawaited(PlatformBrowser.openUrl(widget.url));
                  if (!widget.isInlineExpanded) widget.onClose?.call();
                },
              ),
              _IconAction(
                icon: Icons.refresh_rounded,
                color: theme.headerMuted,
                tooltip: l10n.webChipRefreshLiveTooltip,
                onTap: () => _load(forceRefresh: true),
              ),
              if (widget.onClose != null)
                _IconAction(
                  icon: widget.isInlineExpanded
                      ? Icons.keyboard_arrow_up_rounded
                      : PolyglotIcons.close,
                  color: theme.headerMuted,
                  tooltip: widget.isInlineExpanded
                      ? l10n.webChipCollapseCardTooltip
                      : l10n.commonClose,
                  onTap: widget.onClose!,
                ),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: theme.divider),
        // Body
        AnimatedSize(
          duration: PolyglotMotion.fast(context),
          curve: PolyglotMotion.easeOut,
          alignment: Alignment.topLeft,
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              theme.bodyPaddingX,
              theme.bodyPaddingY,
              theme.bodyPaddingX,
              (theme.bodyPaddingY - 1).clamp(6.0, 28.0),
            ),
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
                        color: theme.primaryBg,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      hasSession
                          ? l10n.webChipFetchingWithBrowser
                          : l10n.webChipFetchingPreview,
                      style: PolyglotTypography.uiLabel(
                        theme.bodyMuted,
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
                    theme.bodySubtitle,
                    size: 11,
                  ),
                ),
              ] else if (info != null) ...[
                Text(
                  info.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.serifTitle
                      ? TextStyle(
                          fontFamily: 'Newsreader',
                          fontFamilyFallback: const ['Georgia', 'Times New Roman', 'serif'],
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                          color: theme.bodyTitle,
                        )
                      : (theme.monoTitle
                            ? PolyglotTypography.mono(
                                theme.bodyTitle,
                                size: 13,
                                weight: FontWeight.w600,
                              )
                            : PolyglotTypography.uiLabel(
                                theme.bodyTitle,
                                size: 13.5,
                                weight: FontWeight.w600,
                              )),
                ),
                if (theme.titleBottomRule) ...[
                  const SizedBox(height: 5),
                  Divider(height: 1, thickness: 1, color: theme.divider),
                ],
                if (info.subtitle != null || info.author != null) ...[
                  const SizedBox(height: 3.5),
                  Text(
                    [
                      if (info.subtitle != null) info.subtitle!,
                      if (info.author != null) info.author!,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.mono(
                      theme.bodySubtitle,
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
                      theme.bodyText,
                      size: 12,
                    ),
                  ),
                ],
                if (info.metrics.isNotEmpty) ...[
                  const SizedBox(height: 9),
                  _buildMetricsSection(l10n, theme, info.metrics),
                ],
                if (info.requiresSignIn || info.botChallenge) ...[
                  const SizedBox(height: 9),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: theme.primaryBg.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(theme.buttonRadius),
                      border: Border.all(
                        color: theme.primaryBg.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.lock_open_rounded,
                          size: 14,
                          color: theme.primaryBg,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            info.botChallenge
                                ? l10n.webChipVerifyInBrowser
                                : l10n.webChipSignInForDetails,
                            style: PolyglotTypography.uiLabel(
                              theme.bodyTitle,
                              size: 11.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _ActionChip(
                          label: l10n.commonSignIn,
                          icon: Icons.open_in_browser_rounded,
                          primary: true,
                          theme: theme,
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
                          ? theme.statusOkFg
                          : theme.bodyMuted,
                    ),
                    const SizedBox(width: 4.5),
                    Text(
                      info.authSourceLabel ??
                          (info.authenticated
                              ? l10n.contextPanelBuiltInBrowser
                              : l10n.webChipProvenancePublic),
                      style: PolyglotTypography.monoBadge(
                        info.authenticated ? theme.statusOkFg : theme.bodyMuted,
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
                          theme.bodyMuted,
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
        ),
        Divider(height: 1, thickness: 1, color: theme.divider),
        // Calm single-row site-contextual hot-path bar
        if (!theme.hideOpenButton || siteActions.isNotEmpty)
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            color: theme.footerBg,
            child: Row(
              children: [
                if (!theme.hideOpenButton)
                  _ActionChip(
                    label: theme.openButtonLabel ?? l10n.commonOpen,
                    tooltip: builtInEnabled
                        ? l10n.webChipOpenInBuiltInTooltip
                        : l10n.browserTabOpenSystemTooltip,
                    icon: theme.openButtonIcon != null
                        ? _iconForAction(theme.openButtonIcon!)
                        : (builtInEnabled
                              ? Icons.web_rounded
                              : Icons.north_east_rounded),
                    primary: true,
                    theme: theme,
                    onTap: () => _openTargetUrl(widget.url),
                  ),
                if (siteActions.isNotEmpty) ...[
                  if (!theme.hideOpenButton)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                      child: Container(
                        width: 1,
                        height: 14,
                        color: theme.divider,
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
                                  label: isCopied
                                      ? l10n.commonCopied
                                      : action.label,
                                  tooltip: action.tooltip,
                                  icon: isCopied
                                      ? PolyglotIcons.check
                                      : _iconForAction(action.icon),
                                  theme: theme,
                                  action: action,
                                  accentTint: isCopied
                                      ? theme.statusOkFg
                                      : null,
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
    );

    // Strictly FLAT, shadowless container defined solely by crisp borders.
    return Container(
      key: const ValueKey<String>('web-chip-interactive-card'),
      decoration: BoxDecoration(
        color: theme.surfaceGradient == null ? theme.surface : null,
        gradient: theme.surfaceGradient,
        borderRadius: BorderRadius.circular(theme.borderRadius),
        border: theme.borderWidth > 0
            ? Border.all(color: theme.border, width: theme.borderWidth)
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: hasLeftRail
          ? Stack(
              children: [
                Padding(
                  padding: EdgeInsets.only(left: theme.accentThickness),
                  child: contentColumn,
                ),
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: theme.accentThickness,
                  child: _buildAccentStrip(
                    theme.accentColors,
                    horizontal: false,
                    thickness: theme.accentThickness,
                  ),
                ),
              ],
            )
          : contentColumn,
    );
  }

  Widget _buildAccentStrip(
    List<Color> colors, {
    required bool horizontal,
    double thickness = 3,
  }) {
    final decoration = colors.length == 1
        ? BoxDecoration(color: colors.first)
        : BoxDecoration(
            gradient: LinearGradient(
              begin: horizontal ? Alignment.centerLeft : Alignment.topCenter,
              end: horizontal ? Alignment.centerRight : Alignment.bottomCenter,
              colors: colors,
            ),
          );
    return Container(
      height: horizontal ? thickness : null,
      width: horizontal ? null : thickness,
      decoration: decoration,
    );
  }

  /// Renders metrics using each target website's signature information layout.
  Widget _buildMetricsSection(
    AppLocalizations l10n,
    WebChipCardTheme theme,
    List<WebChipMetric> metrics,
  ) {
    return switch (theme.metricsLayout) {
      WebChipMetricsLayout.githubDiffBar => _buildGitHubDiffMetrics(theme, metrics),
      WebChipMetricsLayout.gitlabPipelineBar => _buildGitLabMetrics(
        l10n,
        theme,
        metrics,
      ),
      WebChipMetricsLayout.packageScoreboard => _buildPackageScoreboard(theme, metrics),
      WebChipMetricsLayout.editorialStrip => _buildEditorialStrip(theme, metrics),
      WebChipMetricsLayout.pills => _buildPillMetrics(theme, metrics),
    };
  }

  Widget _buildGitHubDiffMetrics(
    WebChipCardTheme theme,
    List<WebChipMetric> metrics,
  ) {
    final diffAddColor = theme.isDarkSurface
        ? const Color(0xFF3FB950)
        : const Color(0xFF1A7F37);
    final diffDelColor = theme.isDarkSurface
        ? const Color(0xFFF85149)
        : const Color(0xFFCF222E);
    final diffNeutralColor = theme.isDarkSurface
        ? const Color(0xFF30363D)
        : const Color(0xFFD1D9E0);

    final widgets = <Widget>[];
    for (final m in metrics) {
      final diffMatch = RegExp(r'\+(\d+)\s*/?\s*-(\d+)').firstMatch(m.value);
      if (diffMatch != null) {
        final adds = int.tryParse(diffMatch.group(1)!) ?? 0;
        final dels = int.tryParse(diffMatch.group(2)!) ?? 0;
        final total = adds + dels;
        var greenBlocks = 0;
        var redBlocks = 0;
        if (total > 0) {
          final maxGreen = dels > 0 ? 4 : 5;
          final minGreen = adds > 0 ? 1 : 0;
          greenBlocks = ((adds / total) * 5).round().clamp(minGreen, maxGreen);
          final remaining = 5 - greenBlocks;
          redBlocks = dels > 0 ? remaining : 0;
        }
        final neutralBlocks = (5 - greenBlocks - redBlocks).clamp(0, 5);

        widgets.add(
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: theme.metricBg,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: theme.metricBorder),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '+$adds',
                  style: PolyglotTypography.monoBadge(
                    diffAddColor,
                    size: 10.5,
                    weight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  '-$dels',
                  style: PolyglotTypography.monoBadge(
                    diffDelColor,
                    size: 10.5,
                    weight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 6),
                for (var i = 0; i < greenBlocks; i++)
                  _diffBlock(diffAddColor),
                for (var i = 0; i < redBlocks; i++)
                  _diffBlock(diffDelColor),
                for (var i = 0; i < neutralBlocks; i++)
                  _diffBlock(diffNeutralColor),
              ],
            ),
          ),
        );
      } else {
        widgets.add(
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: theme.metricBg,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: theme.metricBorder),
            ),
            child: RichText(
              text: TextSpan(
                children: [
                  TextSpan(
                    text: '${m.value} ',
                    style: PolyglotTypography.monoBadge(
                      theme.metricValueColor,
                      size: 10,
                      weight: FontWeight.w600,
                    ),
                  ),
                  TextSpan(
                    text: m.label.toLowerCase(),
                    style: PolyglotTypography.monoBadge(
                      theme.metricLabelColor,
                      size: 10,
                      weight: FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }
    }
    return Wrap(spacing: 6, runSpacing: 6, children: widgets);
  }

  Widget _diffBlock(Color color) => Container(
    width: 6,
    height: 6,
    margin: const EdgeInsets.only(right: 1.5),
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(1.5),
    ),
  );

  Widget _buildGitLabMetrics(
    AppLocalizations l10n,
    WebChipCardTheme theme,
    List<WebChipMetric> metrics,
  ) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final m in metrics)
          if (m.label.toLowerCase() == 'pipeline')
            _gitlabPipelinePill(l10n, theme, m.value)
          else if (m.label.toLowerCase() == 'branch')
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: theme.badgeBg.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: theme.metricBorder),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.fork_right_rounded,
                    size: 11,
                    color: theme.badgeFg,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    m.value,
                    style: PolyglotTypography.monoBadge(
                      theme.metricValueColor,
                      size: 10,
                      weight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            )
          else
            _singlePillMetric(theme, m),
      ],
    );
  }

  Widget _gitlabPipelinePill(
    AppLocalizations l10n,
    WebChipCardTheme theme,
    String status,
  ) {
    final lower = status.toLowerCase();
    final isPassed = lower == 'passed' || lower == 'success';
    final isFailed = lower == 'failed' || lower == 'canceled';
    final color = isPassed
        ? theme.statusOkFg
        : (isFailed ? theme.statusDangerFg : theme.statusInfoFg);
    final icon = isPassed
        ? Icons.check_circle_outline_rounded
        : (isFailed ? Icons.cancel_outlined : Icons.timelapse_rounded);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11.5, color: color),
          const SizedBox(width: 4),
          Text(
            l10n.webChipPipelineStatus(status),
            style: PolyglotTypography.monoBadge(
              color,
              size: 10,
              weight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPackageScoreboard(
    WebChipCardTheme theme,
    List<WebChipMetric> metrics,
  ) {
    final shown = metrics.take(3).toList(growable: false);
    return Container(
      decoration: BoxDecoration(
        color: theme.metricBg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: theme.metricBorder),
      ),
      padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
      child: Row(
        children: [
          for (var i = 0; i < shown.length; i++) ...[
            if (i > 0)
              Container(
                width: 1,
                height: 24,
                color: theme.metricBorder,
              ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      shown[i].value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.monoBadge(
                        theme.metricValueColor,
                        size: 12,
                        weight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      shown[i].label.toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.monoBadge(
                        theme.metricLabelColor,
                        size: 8.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEditorialStrip(
    WebChipCardTheme theme,
    List<WebChipMetric> metrics,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: theme.metricBg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: theme.metricBorder),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 4,
        children: [
          for (final m in metrics)
            RichText(
              text: TextSpan(
                children: [
                  TextSpan(
                    text: '${m.label}: ',
                    style: PolyglotTypography.monoBadge(
                      theme.metricLabelColor,
                      size: 10,
                      weight: FontWeight.w500,
                    ),
                  ),
                  TextSpan(
                    text: m.value,
                    style: PolyglotTypography.monoBadge(
                      theme.metricValueColor,
                      size: 10,
                      weight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPillMetrics(
    WebChipCardTheme theme,
    List<WebChipMetric> metrics,
  ) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final m in metrics) _singlePillMetric(theme, m),
      ],
    );
  }

  Widget _singlePillMetric(WebChipCardTheme theme, WebChipMetric m) {
    final isPriority = m.label.toLowerCase() == 'priority';
    final dotColor = isPriority
        ? (m.value.toLowerCase().contains('urgent') ||
                  m.value.toLowerCase().contains('high')
              ? theme.statusWarnFg
              : theme.statusInfoFg)
        : null;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: theme.metricBg,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: theme.metricBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dotColor != null) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: dotColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
          ],
          Text(
            '${m.label}: ',
            style: PolyglotTypography.monoBadge(
              theme.metricLabelColor,
              size: 10,
              weight: FontWeight.w500,
            ),
          ),
          Text(
            m.value,
            style: PolyglotTypography.monoBadge(
              theme.metricValueColor,
              size: 10,
              weight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusPill(
    WebChipCardTheme theme,
    String label,
    WebChipLiveTone tone,
  ) {
    final displayText = theme.uppercaseStatus ? label.toUpperCase() : label;
    final fg = switch (tone) {
      WebChipLiveTone.ok => theme.statusOkFg,
      WebChipLiveTone.warn => theme.statusWarnFg,
      WebChipLiveTone.danger => theme.statusDangerFg,
      WebChipLiveTone.info => theme.statusInfoFg,
      WebChipLiveTone.neutral => theme.statusNeutralFg,
    };
    if (theme.solidStatusPill) {
      return _SmallPill(
        text: displayText,
        bg: fg,
        fg: Colors.white,
        radius: 10,
      );
    }
    // On colored/dark header banners (pub.dev navy, arXiv crimson, HN orange,
    // Stripe navy), ensure the header status badge always meets crisp contrast.
    final contrastOnHeader = WebChipCssExtractor.contrastRatio(
      fg.toARGB32(),
      theme.headerBg.toARGB32(),
    );
    if (contrastOnHeader < 3.6) {
      final whiteRatio = WebChipCssExtractor.contrastRatio(
        0xFFFFFFFF,
        theme.headerBg.toARGB32(),
      );
      final darkRatio = WebChipCssExtractor.contrastRatio(
        0xFF111111,
        theme.headerBg.toARGB32(),
      );
      final useWhite = whiteRatio >= darkRatio;
      final pillFg = useWhite ? Colors.white : const Color(0xFF111111);
      return _SmallPill(
        text: displayText,
        bg: pillFg.withValues(alpha: useWhite ? 0.2 : 0.14),
        fg: pillFg,
      );
    }
    return _SmallPill(
      text: displayText,
      bg: fg.withValues(alpha: 0.16),
      fg: fg,
    );
  }
}

final class _SmallPill extends StatelessWidget {
  const _SmallPill({
    required this.text,
    required this.bg,
    required this.fg,
    this.radius = 4,
  });

  final String text;
  final Color bg;
  final Color fg;
  final double radius;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(radius),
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
    required this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(5),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(icon, size: 13.5, color: color),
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
    required this.theme,
    this.tooltip,
    this.primary = false,
    this.accentTint,
    this.action,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final WebChipCardTheme theme;
  final String? tooltip;
  final bool primary;
  final Color? accentTint;
  final WebChipQuickAction? action;

  @override
  Widget build(BuildContext context) {
    final effectiveStyle = action?.buttonStyle ??
        (primary ? WebChipButtonVisualStyle.primary : theme.buttonStyle);
    final radius = action?.borderRadius ?? theme.buttonRadius;
    final borderWidth = action?.borderWidth ?? theme.buttonBorderWidth;
    final padX = theme.buttonPaddingX ?? (primary ? 10.0 : 8.0);
    final padY = theme.buttonPaddingY ?? 4.5;

    LinearGradient? bgGradient;
    if (action?.gradientArgbs != null && action!.gradientArgbs!.length >= 2) {
      bgGradient = buildWebChipLinearGradient(
        WebChipYamlGradientSpec(
          colorArgbs: action!.gradientArgbs!,
          angleDeg: action!.gradientAngleDeg ?? 90,
        ),
      );
    } else if (primary && theme.primaryButtonGradient != null) {
      bgGradient = theme.primaryButtonGradient;
    } else if (effectiveStyle == WebChipButtonVisualStyle.gradient &&
        theme.primaryButtonGradient != null) {
      bgGradient = theme.primaryButtonGradient;
    }

    Color? bgColor;
    Color fgColor;
    Color? borderColor;

    if (bgGradient != null) {
      bgColor = null;
      final firstStop = bgGradient.colors.first.toARGB32();
      fgColor = accentTint ??
          (action?.textArgb != null
              ? Color(action!.textArgb!)
              : (primary
                    ? theme.primaryFg
                    : Color(
                        WebChipYamlParser.readableForegroundFor(firstStop),
                      )));
      borderColor = action?.borderArgb != null
          ? Color(action!.borderArgb!)
          : (primary ? theme.primaryButtonBorder : null);
    } else if (action?.backgroundArgb != null) {
      bgColor = Color(action!.backgroundArgb!);
      fgColor = accentTint ??
          (action?.textArgb != null
              ? Color(action!.textArgb!)
              : Color(
                  WebChipYamlParser.readableForegroundFor(
                    action!.backgroundArgb!,
                  ),
                ));
      borderColor = action?.borderArgb != null
          ? Color(action!.borderArgb!)
          : null;
    } else {
      switch (effectiveStyle) {
        case WebChipButtonVisualStyle.primary:
        case WebChipButtonVisualStyle.filled:
          bgColor = theme.primaryBg;
          fgColor = accentTint ??
              (action?.textArgb != null
                  ? Color(action!.textArgb!)
                  : theme.primaryFg);
          borderColor = action?.borderArgb != null
              ? Color(action!.borderArgb!)
              : theme.primaryButtonBorder;
        case WebChipButtonVisualStyle.tonal:
          bgColor = theme.primaryBg.withValues(alpha: 0.15);
          final rawTonalFg = accentTint ??
              (action?.textArgb != null
                  ? Color(action!.textArgb!)
                  : theme.primaryBg);
          fgColor =
              (action?.textArgb == null &&
                  accentTint == null &&
                  context.isDark &&
                  WebChipCssExtractor.contrastRatio(
                        rawTonalFg.toARGB32(),
                        theme.footerBg.toARGB32(),
                      ) <
                      4.2)
              ? Color.lerp(rawTonalFg, Colors.white, 0.45)!
              : rawTonalFg;
          borderColor = action?.borderArgb != null
              ? Color(action!.borderArgb!)
              : theme.primaryBg.withValues(alpha: 0.30);
        case WebChipButtonVisualStyle.outlined:
          bgColor = Colors.transparent;
          fgColor = accentTint ??
              (action?.textArgb != null
                  ? Color(action!.textArgb!)
                  : theme.secondaryFg);
          borderColor = action?.borderArgb != null
              ? Color(action!.borderArgb!)
              : theme.secondaryBorder;
        case WebChipButtonVisualStyle.ghost:
          bgColor = Colors.transparent;
          fgColor = accentTint ??
              (action?.textArgb != null
                  ? Color(action!.textArgb!)
                  : theme.secondaryFg);
          borderColor = action?.borderArgb != null
              ? Color(action!.borderArgb!)
              : null;
        case WebChipButtonVisualStyle.secondary:
        case WebChipButtonVisualStyle.gradient:
        case null:
          bgColor = primary ? theme.primaryBg : theme.secondaryBg;
          fgColor = accentTint ??
              (action?.textArgb != null
                  ? Color(action!.textArgb!)
                  : (primary ? theme.primaryFg : theme.secondaryFg));
          borderColor = action?.borderArgb != null
              ? Color(action!.borderArgb!)
              : (primary ? theme.primaryButtonBorder : theme.secondaryBorder);
      }
    }

    final isStrongWeight =
        primary ||
        effectiveStyle == WebChipButtonVisualStyle.primary ||
        effectiveStyle == WebChipButtonVisualStyle.filled ||
        effectiveStyle == WebChipButtonVisualStyle.gradient;

    final chip = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(radius),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: padX, vertical: padY),
        decoration: BoxDecoration(
          color: bgColor,
          gradient: bgGradient,
          borderRadius: BorderRadius.circular(radius),
          border: (borderColor != null && borderWidth > 0)
              ? Border.all(color: borderColor, width: borderWidth)
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: fgColor),
            const SizedBox(width: 4.5),
            Text(
              label,
              style: PolyglotTypography.uiLabel(
                fgColor,
                size: 11,
                weight: isStrongWeight ? FontWeight.w600 : FontWeight.w500,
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
