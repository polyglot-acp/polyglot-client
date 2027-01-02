import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'theme/yingzao_theme.dart';

typedef OpenExternalUrlCallback = void Function(Uri uri);

/// Live text-anchor metadata for a tapped Markdown link (`K05`).
///
/// Tracks `clickedTextOffset` so wrapped multi-line links re-anchor to the
/// specific segment the user clicked rather than jumping to line 1.
@immutable
final class LinkTapAnchor {
  const LinkTapAnchor({
    required this.uri,
    required this.label,
    required this.paragraphKey,
    required this.startOffset,
    required this.endOffset,
    required this.clickedTextOffset,
  });

  final Uri uri;
  final String label;
  final GlobalKey paragraphKey;
  final int startOffset;
  final int endOffset;
  final int clickedTextOffset;

  /// Resolves the live bounding box of the clicked link segment inside its
  /// [RenderParagraph] and whether any non-whitespace prose sits to its right
  /// on the same visual line (so wide side-dock leaders never cut across text).
  ({Rect box, bool hasTrailingTextOnLine})? resolveLocalLayout() {
    final renderObj = paragraphKey.currentContext?.findRenderObject();
    if (renderObj == null || !renderObj.attached) return null;
    RenderParagraph? paragraph;
    if (renderObj is RenderParagraph) {
      paragraph = renderObj;
    } else {
      void findParagraph(RenderObject child) {
        if (paragraph != null) return;
        if (child is RenderParagraph) {
          paragraph = child;
          return;
        }
        child.visitChildren(findParagraph);
      }

      renderObj.visitChildren(findParagraph);
    }
    if (paragraph == null || !paragraph!.hasSize) return null;

    final clampedStart = math.max(0, startOffset);
    final clampedEnd = math.max(clampedStart + 1, endOffset);
    final boxes = paragraph!.getBoxesForSelection(
      TextSelection(baseOffset: clampedStart, extentOffset: clampedEnd),
    );
    if (boxes.isEmpty) return null;

    final charOffset = clickedTextOffset.clamp(clampedStart, clampedEnd - 1);
    Rect targetRect = boxes.first.toRect();
    if (boxes.length > 1) {
      final charBoxes = paragraph!.getBoxesForSelection(
        TextSelection(baseOffset: charOffset, extentOffset: charOffset + 1),
      );
      if (charBoxes.isNotEmpty) {
        final charCenter = charBoxes.first.toRect().center;
        for (final box in boxes) {
          final rect = box.toRect();
          if (rect.contains(charCenter)) {
            targetRect = rect;
            break;
          }
        }
      }
    }

    // Check whether any non-whitespace text appears to the right of `targetRect`
    // on the same visual line inside this paragraph.
    var hasTrailingTextOnLine = false;
    final plainText = paragraph!.text.toPlainText();
    if (clampedEnd < plainText.length) {
      var nextNonWs = clampedEnd;
      while (nextNonWs < plainText.length &&
          plainText[nextNonWs] != '\n' &&
          plainText[nextNonWs].trim().isEmpty) {
        nextNonWs++;
      }
      if (nextNonWs < plainText.length && plainText[nextNonWs] != '\n') {
        // Select through the rest of the logical line (until '\n' or end) so
        // UTF-16 surrogate pairs (e.g. emoji) and grapheme clusters are never
        // split mid-codepoint.
        final nlIdx = plainText.indexOf('\n', nextNonWs);
        final segEnd = nlIdx == -1 ? plainText.length : nlIdx;
        final tailBoxes = paragraph!.getBoxesForSelection(
          TextSelection(baseOffset: nextNonWs, extentOffset: segEnd),
        );
        for (final tb in tailBoxes) {
          final r = tb.toRect();
          if ((r.top - targetRect.top).abs() < targetRect.height * 0.65 &&
              r.right > targetRect.right + 2.0) {
            hasTrailingTextOnLine = true;
            break;
          }
        }
      }
    }

    return (box: targetRect, hasTrailingTextOnLine: hasTrailingTextOnLine);
  }
}

/// Explicit controller exposed to the enclosing page so `Esc` and session
/// lifecycle handlers can inspect/dismiss the active link bar cleanly.
final class LinkInspectorController {
  _LinkInspectorHostState? _state;

  bool get isOpen => _state?.isOpen ?? false;

  void dismiss() => _state?.dismiss();

  void dispose() => _state = null;

  void _attach(_LinkInspectorHostState state) => _state = state;

  void _detach(_LinkInspectorHostState state) {
    if (identical(_state, state)) _state = null;
  }
}

/// Compact, zero-reflow floating link bar (`K05`).
///
/// Layout invariants:
/// - Prose NEVER shifts or reflows when a link is inspected.
/// - When right-side whitespace comfortably fits the bar, docks to the side
///   with a quiet 1px elbow leader line.
/// - On standard / narrow windows, docks compactly right below (or above) the
///   tapped link and draws NO leader line so no stroke cuts across prose.
/// - Zero automatic network requests (real web preview unfurler lands in
///   Batch 2 as an independent extension).
class LinkInspectorHost extends StatefulWidget {
  const LinkInspectorHost({
    super.key,
    required this.sessionKey,
    required this.child,
    this.controller,
    this.onOpenExternalUrl,
  });

  final String sessionKey;
  final Widget child;
  final LinkInspectorController? controller;
  final OpenExternalUrlCallback? onOpenExternalUrl;

  static LinkInspectorHostState? maybeOf(BuildContext context) {
    return context.findAncestorStateOfType<_LinkInspectorHostState>();
  }

  @override
  State<LinkInspectorHost> createState() => _LinkInspectorHostState();
}

abstract class LinkInspectorHostState extends State<LinkInspectorHost> {
  void inspectLink(LinkTapAnchor anchor);
  void dismiss();
  bool get isOpen;
}

class _LinkInspectorHostState extends LinkInspectorHostState
    with SingleTickerProviderStateMixin {
  static const double _kProseMaxWidth = 740.0;
  static const double _kBarWidth = 292.0;
  static const double _kBarHeight = 96.0;
  static const double _kTopSafeInset = 56.0;
  static const double _kBottomSafeInset = 14.0;
  static const Object _kTapRegionGroup = Object();

  final GlobalKey _hostKey = GlobalKey();
  late final AnimationController _revealController;
  late final Animation<double> _revealOpacity;

  LinkTapAnchor? _activeAnchor;
  Rect? _anchorRectInHost;
  bool _anchorHasTrailingText = false;
  bool _pinned = false;
  bool _scrolling = false;
  bool _copied = false;
  bool _reanchorScheduled = false;
  Size? _lastLayoutSize;

  @override
  bool get isOpen => _activeAnchor != null;

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this);
    _revealController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 160),
    );
    _revealOpacity = _revealController.drive(
      CurveTween(curve: Curves.easeOutCubic),
    );
  }

  @override
  void didUpdateWidget(covariant LinkInspectorHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
    if (oldWidget.sessionKey != widget.sessionKey && _activeAnchor != null) {
      _activeAnchor = null;
      _anchorRectInHost = null;
      _anchorHasTrailingText = false;
      _pinned = false;
      _scrolling = false;
      _copied = false;
      _revealController.reset();
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    _revealController.dispose();
    super.dispose();
  }

  @override
  void inspectLink(LinkTapAnchor anchor) {
    final resolved = _computeAnchorLayoutInHost(anchor);
    final reduced = MediaQuery.disableAnimationsOf(context);
    setState(() {
      _activeAnchor = anchor;
      _anchorRectInHost = resolved?.rect;
      _anchorHasTrailingText = resolved?.hasTrailingTextOnLine ?? true;
      _pinned = false;
      _scrolling = false;
      _copied = false;
    });
    if (reduced) {
      _revealController.value = 1.0;
    } else {
      _revealController.forward(from: 0.0);
    }
  }

  @override
  void dismiss() {
    if (_activeAnchor == null) return;
    setState(() {
      _activeAnchor = null;
      _anchorRectInHost = null;
      _anchorHasTrailingText = false;
      _pinned = false;
      _scrolling = false;
      _copied = false;
    });
    _revealController.reset();
  }

  void _togglePin() => setState(() => _pinned = !_pinned);

  void _schedulePostFrameReanchor() {
    if (_reanchorScheduled || _activeAnchor == null) return;
    _reanchorScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reanchorScheduled = false;
      if (!mounted || _activeAnchor == null) return;
      final resolved = _computeAnchorLayoutInHost(_activeAnchor!);
      final updated = resolved?.rect;
      final hostSize = _hostSize();
      final visible =
          updated != null &&
          hostSize != null &&
          updated.bottom >= _kTopSafeInset &&
          updated.top <= hostSize.height - _kBottomSafeInset &&
          updated.right >= 0 &&
          updated.left <= hostSize.width;
      if (!visible) {
        if (_pinned) {
          setState(() {
            _scrolling = false;
            _anchorRectInHost = null;
            _anchorHasTrailingText = true;
          });
        } else {
          dismiss();
        }
      } else {
        setState(() {
          _scrolling = false;
          _anchorRectInHost = updated;
          _anchorHasTrailingText = resolved!.hasTrailingTextOnLine;
        });
      }
    });
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (_activeAnchor == null) return false;
    if (notification is ScrollStartNotification) {
      if (!_scrolling) setState(() => _scrolling = true);
    } else if (notification is ScrollEndNotification) {
      _schedulePostFrameReanchor();
    }
    return false;
  }

  Size? _hostSize() {
    final box = _hostKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.size;
  }

  ({Rect rect, bool hasTrailingTextOnLine})? _computeAnchorLayoutInHost(
    LinkTapAnchor anchor,
  ) {
    final hostBox = _hostKey.currentContext?.findRenderObject() as RenderBox?;
    final paraBox =
        anchor.paragraphKey.currentContext?.findRenderObject() as RenderBox?;
    if (hostBox == null ||
        !hostBox.hasSize ||
        paraBox == null ||
        !paraBox.hasSize ||
        !paraBox.attached) {
      return null;
    }
    final layout = anchor.resolveLocalLayout();
    if (layout == null) return null;
    final topLeft = paraBox.localToGlobal(
      layout.box.topLeft,
      ancestor: hostBox,
    );
    return (
      rect: Rect.fromLTWH(
        topLeft.dx,
        topLeft.dy,
        layout.box.width,
        layout.box.height,
      ),
      hasTrailingTextOnLine: layout.hasTrailingTextOnLine,
    );
  }

  ({Rect rect, bool sideDocked}) _computePlacement(
    Size hostSize,
    Rect? anchorRect,
  ) {
    final proseRightEdge = (hostSize.width + _kProseMaxWidth) / 2;
    final rightMargin = hostSize.width - proseRightEdge;
    final canSideDock = rightMargin >= (_kBarWidth + 24);

    if (canSideDock) {
      final left = (proseRightEdge + 16)
          .clamp(14.0, math.max(14.0, hostSize.width - _kBarWidth - 14))
          .toDouble();
      final rawTop =
          (anchorRect?.center.dy ?? (_kTopSafeInset + 32)) - 20.0;
      final top = rawTop
          .clamp(
            _kTopSafeInset,
            math.max(
              _kTopSafeInset,
              hostSize.height - _kBarHeight - _kBottomSafeInset,
            ),
          )
          .toDouble();
      return (
        rect: Rect.fromLTWH(left, top, _kBarWidth, _kBarHeight),
        sideDocked: true,
      );
    }

    if (anchorRect != null) {
      final left = anchorRect.left
          .clamp(14.0, math.max(14.0, hostSize.width - _kBarWidth - 14))
          .toDouble();
      final belowTop = anchorRect.bottom + 8;
      final aboveTop = anchorRect.top - _kBarHeight - 8;
      final double top;
      if (belowTop + _kBarHeight <= hostSize.height - _kBottomSafeInset) {
        top = belowTop;
      } else if (aboveTop >= _kTopSafeInset) {
        top = aboveTop;
      } else {
        top = belowTop
            .clamp(
              _kTopSafeInset,
              math.max(
                _kTopSafeInset,
                hostSize.height - _kBarHeight - _kBottomSafeInset,
              ),
            )
            .toDouble();
      }
      return (
        rect: Rect.fromLTWH(left, top, _kBarWidth, _kBarHeight),
        sideDocked: false,
      );
    }

    final left = math.max(14.0, hostSize.width - _kBarWidth - 16);
    return (
      rect: Rect.fromLTWH(left, _kTopSafeInset + 8, _kBarWidth, _kBarHeight),
      sideDocked: false,
    );
  }

  Future<void> _copyUrl(Uri uri) async {
    await Clipboard.setData(ClipboardData(text: uri.toString()));
    if (!mounted) return;
    setState(() => _copied = true);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final hostSize = Size(constraints.maxWidth, constraints.maxHeight);
        if (_lastLayoutSize != hostSize) {
          _lastLayoutSize = hostSize;
          if (_activeAnchor != null) {
            _schedulePostFrameReanchor();
          }
        }

        final anchor = _activeAnchor;
        final placement = anchor == null
            ? null
            : _computePlacement(hostSize, _anchorRectInHost);

        return NotificationListener<ScrollNotification>(
          onNotification: _onScrollNotification,
          child: Stack(
            key: _hostKey,
            clipBehavior: Clip.none,
            children: <Widget>[
              widget.child,
              // Draw quiet 1px elbow leader ONLY when truly side-docked with
              // open whitespace AND no trailing prose to the right on the same
              // visual line (so no stroke ever crosses subsequent text).
              if (anchor != null &&
                  placement != null &&
                  placement.sideDocked &&
                  !_anchorHasTrailingText &&
                  _anchorRectInHost != null &&
                  !_scrolling)
                Positioned.fill(
                  child: IgnorePointer(
                    child: AnimatedBuilder(
                      animation: _revealOpacity,
                      builder: (context, _) {
                        return CustomPaint(
                          painter: _SideLeaderPainter(
                            anchorRect: _anchorRectInHost!,
                            cardRect: placement.rect,
                            lineColor: palette.blueprintLine,
                            progress: _revealOpacity.value,
                          ),
                        );
                      },
                    ),
                  ),
                ),
              if (anchor != null && placement != null)
                Positioned(
                  left: placement.rect.left,
                  top: placement.rect.top,
                  width: placement.rect.width,
                  child: TapRegion(
                    groupId: _kTapRegionGroup,
                    onTapOutside: (_) {
                      if (!_pinned) dismiss();
                    },
                    child: FadeTransition(
                      opacity: _revealOpacity,
                      child: _CompactLinkBar(
                        uri: anchor.uri,
                        label: anchor.label,
                        pinned: _pinned,
                        copied: _copied,
                        onTogglePin: _togglePin,
                        onClose: dismiss,
                        onCopy: () => _copyUrl(anchor.uri),
                        onOpen: () => widget.onOpenExternalUrl?.call(anchor.uri),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _SideLeaderPainter extends CustomPainter {
  const _SideLeaderPainter({
    required this.anchorRect,
    required this.cardRect,
    required this.lineColor,
    required this.progress,
  });

  final Rect anchorRect;
  final Rect cardRect;
  final Color lineColor;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0.01) return;
    final start = Offset(anchorRect.right + 4, anchorRect.center.dy);
    final end = Offset(
      cardRect.left,
      (cardRect.top + 20).clamp(cardRect.top + 10, cardRect.bottom - 10),
    );
    final midX = start.dx + ((end.dx - start.dx) * 0.45);
    final p1 = Offset(midX, start.dy);
    final p2 = Offset(midX, end.dy);

    final fullPath = Path()
      ..moveTo(start.dx, start.dy)
      ..lineTo(p1.dx, p1.dy)
      ..lineTo(p2.dx, p2.dy)
      ..lineTo(end.dx, end.dy);
    final metrics = fullPath.computeMetrics().toList();
    if (metrics.isEmpty) return;

    final metric = metrics.first;
    final partial = metric.extractPath(0, metric.length * progress);

    canvas.drawPath(
      partial,
      Paint()
        ..color = lineColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..isAntiAlias = true,
    );
    canvas.drawCircle(
      start,
      2.5,
      Paint()
        ..color = lineColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1,
    );
  }

  @override
  bool shouldRepaint(covariant _SideLeaderPainter oldDelegate) =>
      anchorRect != oldDelegate.anchorRect ||
      cardRect != oldDelegate.cardRect ||
      lineColor != oldDelegate.lineColor ||
      progress != oldDelegate.progress;
}

class _CompactLinkBar extends StatelessWidget {
  const _CompactLinkBar({
    required this.uri,
    required this.label,
    required this.pinned,
    required this.copied,
    required this.onTogglePin,
    required this.onClose,
    required this.onCopy,
    required this.onOpen,
  });

  final Uri uri;
  final String label;
  final bool pinned;
  final bool copied;
  final VoidCallback onTogglePin;
  final VoidCallback onClose;
  final VoidCallback onCopy;
  final VoidCallback onOpen;

  String _readablePath(Uri u) {
    final path = u.path.isEmpty || u.path == '/' ? '' : u.path;
    final query = u.hasQuery ? '?${u.query}' : '';
    final fragment = u.hasFragment ? '#${u.fragment}' : '';
    final combined = '$path$query$fragment';
    return combined.isEmpty ? u.toString() : combined;
  }

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final host = uri.host.isEmpty ? uri.scheme : uri.host;
    final pathText = _readablePath(uri);
    final trimmedLabel = label.trim();
    final showLabel =
        trimmedLabel.isNotEmpty &&
        trimmedLabel != uri.toString() &&
        trimmedLabel != host;

    return Material(
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.fromLTRB(11, 8, 9, 8),
        decoration: BoxDecoration(
          color: palette.elevated,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: pinned
                ? palette.accent.withValues(alpha: 0.55)
                : palette.borderStrong,
          ),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: palette.isDark
                  ? const Color(0x66000000)
                  : const Color(0x1C181B22),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Icon(
                  Icons.public_rounded,
                  size: 13,
                  color: palette.linkText,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    showLabel ? '$host · $trimmedLabel' : host,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: palette.uiLabelStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                      height: 1.15,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                _MiniBarIconButton(
                  tooltip: pinned ? 'Unpin' : 'Pin',
                  icon: pinned ? Icons.push_pin : Icons.push_pin_outlined,
                  color: pinned ? palette.accent : palette.textMuted,
                  onTap: onTogglePin,
                ),
                _MiniBarIconButton(
                  tooltip: 'Close (Esc)',
                  icon: Icons.close_rounded,
                  color: palette.textMuted,
                  onTap: onClose,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              pathText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: palette.monoStyle(
                fontSize: 11,
                color: palette.textSecondary,
                height: 1.25,
              ),
            ),
            const SizedBox(height: 7),
            Row(
              children: <Widget>[
                _CompactBarAction(
                  icon: Icons.open_in_new_rounded,
                  label: 'Open',
                  primary: true,
                  onTap: onOpen,
                ),
                const SizedBox(width: 6),
                _CompactBarAction(
                  icon: copied ? Icons.check_rounded : Icons.copy_rounded,
                  label: copied ? 'Copied' : 'Copy',
                  primary: false,
                  accentOverride: copied ? palette.ok : null,
                  onTap: onCopy,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniBarIconButton extends StatelessWidget {
  const _MiniBarIconButton({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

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

class _CompactBarAction extends StatelessWidget {
  const _CompactBarAction({
    required this.icon,
    required this.label,
    required this.primary,
    required this.onTap,
    this.accentOverride,
  });

  final IconData icon;
  final String label;
  final bool primary;
  final VoidCallback onTap;
  final Color? accentOverride;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final fg = accentOverride ??
        (primary ? palette.accent : palette.textSecondary);
    final bg = primary
        ? palette.accentSubtle
        : palette.hull.withValues(alpha: 0.72);
    final border = primary
        ? palette.accent.withValues(alpha: 0.35)
        : palette.hairline;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Icon(icon, size: 12.5, color: fg),
            const SizedBox(width: 5),
            Text(
              label,
              style: palette.uiLabelStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: fg,
                height: 1.1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
