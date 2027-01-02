import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'theme/yingzao_theme.dart';

/// Anchor data emitted when the user cleanly taps a Markdown link (`K05`).
final class LinkTapAnchor {
  const LinkTapAnchor({
    required this.uri,
    required this.label,
    required this.paragraphKey,
    required this.localBox,
  });

  final Uri uri;
  final String label;
  final GlobalKey paragraphKey;
  final Rect localBox;
}

typedef LinkTapCallback = void Function(LinkTapAnchor anchor);
typedef OpenExternalUrlCallback = void Function(Uri uri);

/// Session-scoped host rendering the `K05` Blueprint Detail Callout card in an
/// isolated overlay layer above the transcript — zero layout reflow, zero
/// interference with prose text selection.
class LinkInspectorHost extends StatefulWidget {
  const LinkInspectorHost({
    super.key,
    required this.sessionKey,
    required this.scrollController,
    required this.onOpenExternalUrl,
    required this.child,
  });

  /// Changing [sessionKey] immediately dismisses any open or pinned card.
  final String sessionKey;
  final ScrollController scrollController;
  final OpenExternalUrlCallback onOpenExternalUrl;
  final Widget child;

  static LinkInspectorHostState? maybeOf(BuildContext context) {
    return context.findAncestorStateOfType<LinkInspectorHostState>();
  }

  @override
  State<LinkInspectorHost> createState() => LinkInspectorHostState();
}

class LinkInspectorHostState extends State<LinkInspectorHost>
    with SingleTickerProviderStateMixin {
  final GlobalKey _hostKey = GlobalKey();
  late final AnimationController _revealController;

  LinkTapAnchor? _activeAnchor;
  Rect? _anchorRectInHost;
  bool _pinned = false;
  bool _scrolling = false;
  bool _copied = false;
  Offset _normalizedPointer = Offset.zero;

  static const double _kCardWidth = 312.0;
  static const double _kCardMaxHeight = 264.0;
  static const double _kTopSafeInset = 56.0;
  static const double _kBottomSafeInset = 18.0;
  static const double _kProseMaxWidth = 740.0;

  @override
  void initState() {
    super.initState();
    _revealController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
  }

  @override
  void didUpdateWidget(covariant LinkInspectorHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionKey != widget.sessionKey && _activeAnchor != null) {
      dismiss();
    }
  }

  @override
  void dispose() {
    _revealController.dispose();
    super.dispose();
  }

  void inspectLink(LinkTapAnchor anchor) {
    final rect = _computeAnchorRectInHost(anchor);
    if (rect == null) return;
    final reduced = MediaQuery.disableAnimationsOf(context);
    setState(() {
      _activeAnchor = anchor;
      _anchorRectInHost = rect;
      _pinned = false;
      _scrolling = false;
      _copied = false;
      _normalizedPointer = Offset.zero;
    });
    if (reduced) {
      _revealController.value = 1.0;
    } else {
      _revealController.forward(from: 0.0);
    }
  }

  void dismiss() {
    if (_activeAnchor == null) return;
    setState(() {
      _activeAnchor = null;
      _anchorRectInHost = null;
      _pinned = false;
      _scrolling = false;
      _copied = false;
      _normalizedPointer = Offset.zero;
    });
    _revealController.reset();
  }

  void _togglePin() {
    setState(() => _pinned = !_pinned);
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (_activeAnchor == null) return false;
    if (notification is ScrollStartNotification) {
      if (!_scrolling) setState(() => _scrolling = true);
    } else if (notification is ScrollEndNotification) {
      final updated = _computeAnchorRectInHost(_activeAnchor!);
      final hostSize = _hostSize();
      final visible =
          updated != null &&
          hostSize != null &&
          updated.bottom >= _kTopSafeInset &&
          updated.top <= hostSize.height - _kBottomSafeInset;
      if (!visible) {
        if (_pinned) {
          setState(() {
            _scrolling = false;
            _anchorRectInHost = null;
          });
        } else {
          dismiss();
        }
      } else {
        setState(() {
          _scrolling = false;
          _anchorRectInHost = updated;
        });
      }
    }
    return false;
  }

  Size? _hostSize() {
    final box = _hostKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    return box.size;
  }

  Rect? _computeAnchorRectInHost(LinkTapAnchor anchor) {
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
    final topLeft = paraBox.localToGlobal(
      anchor.localBox.topLeft,
      ancestor: hostBox,
    );
    return Rect.fromLTWH(
      topLeft.dx,
      topLeft.dy,
      anchor.localBox.width,
      anchor.localBox.height,
    );
  }

  Rect _computeCardRect(Size hostSize, Rect? anchorRect) {
    final proseRightEdge = (hostSize.width + _kProseMaxWidth) / 2;
    final rightMargin = hostSize.width - proseRightEdge;
    final hasWideMargin = rightMargin >= (_kCardWidth + 28);

    final double left;
    double top;
    if (hasWideMargin) {
      left = (proseRightEdge + 18).clamp(
        16.0,
        math.max(16.0, hostSize.width - _kCardWidth - 16),
      );
      top = (anchorRect?.top ?? (_kTopSafeInset + 16)) - 22;
    } else if (anchorRect != null) {
      left = (anchorRect.left).clamp(
        16.0,
        math.max(16.0, hostSize.width - _kCardWidth - 16),
      );
      final belowTop = anchorRect.bottom + 14;
      if (belowTop + _kCardMaxHeight <= hostSize.height - _kBottomSafeInset) {
        top = belowTop;
      } else {
        top = anchorRect.top - _kCardMaxHeight - 14;
      }
    } else {
      left = math.max(16.0, hostSize.width - _kCardWidth - 20);
      top = _kTopSafeInset + 16;
    }

    top = top.clamp(
      _kTopSafeInset,
      math.max(_kTopSafeInset, hostSize.height - _kCardMaxHeight - _kBottomSafeInset),
    );
    return Rect.fromLTWH(left, top, _kCardWidth, _kCardMaxHeight);
  }

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final anchor = _activeAnchor;

    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: LayoutBuilder(
        key: _hostKey,
        builder: (context, constraints) {
          final hostSize = Size(constraints.maxWidth, constraints.maxHeight);
          final cardRect = anchor == null
              ? null
              : _computeCardRect(hostSize, _anchorRectInHost);

          return Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              widget.child,
              if (anchor != null && cardRect != null) ...<Widget>[
                // 1. Blueprint callout leader polyline (IgnorePointer: never blocks prose).
                if (!_scrolling && _anchorRectInHost != null)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: AnimatedBuilder(
                        animation: _revealController,
                        builder: (context, _) {
                          final lineT = Curves.easeOutCubic.transform(
                            (_revealController.value / 0.55).clamp(0.0, 1.0),
                          );
                          return CustomPaint(
                            painter: _BlueprintLeaderPainter(
                              anchorRect: _anchorRectInHost!,
                              cardRect: cardRect,
                              color: palette.blueprintLine,
                              progress: lineT,
                            ),
                          );
                        },
                      ),
                    ),
                  ),

                // 2. Floating inspection detail card (TapRegion dismisses outside when unpinned).
                Positioned(
                  left: cardRect.left,
                  top: cardRect.top,
                  width: cardRect.width,
                  child: TapRegion(
                    onTapOutside: (_) {
                      if (!_pinned) dismiss();
                    },
                    child: AnimatedBuilder(
                      animation: _revealController,
                      builder: (context, child) {
                        final cardT = Curves.easeOutCubic.transform(
                          ((_revealController.value - 0.25) / 0.75)
                              .clamp(0.0, 1.0),
                        );
                        return Opacity(
                          opacity: cardT,
                          child: Transform.scale(
                            scale: 0.95 + (0.05 * cardT),
                            alignment: Alignment.topLeft,
                            child: child,
                          ),
                        );
                      },
                      child: _BlueprintLinkCard(
                        anchor: anchor,
                        pinned: _pinned,
                        copied: _copied,
                        normalizedPointer: _normalizedPointer,
                        onPointerShift: (offset) {
                          if (!MediaQuery.disableAnimationsOf(context)) {
                            setState(() => _normalizedPointer = offset);
                          }
                        },
                        onPointerExit: () {
                          if (_normalizedPointer != Offset.zero) {
                            setState(() => _normalizedPointer = Offset.zero);
                          }
                        },
                        onTogglePin: _togglePin,
                        onClose: dismiss,
                        onCopy: () {
                          Clipboard.setData(
                            ClipboardData(text: anchor.uri.toString()),
                          );
                          setState(() => _copied = true);
                        },
                        onOpen: () => widget.onOpenExternalUrl(anchor.uri),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _BlueprintLeaderPainter extends CustomPainter {
  const _BlueprintLeaderPainter({
    required this.anchorRect,
    required this.cardRect,
    required this.color,
    required this.progress,
  });

  final Rect anchorRect;
  final Rect cardRect;
  final Color color;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0.01) return;

    final cardOnRight = cardRect.left >= anchorRect.right - 8;
    final start = cardOnRight
        ? Offset(anchorRect.right + 4, anchorRect.center.dy)
        : Offset(anchorRect.center.dx, anchorRect.bottom + 3);
    final end = cardOnRight
        ? Offset(
            cardRect.left,
            anchorRect.center.dy.clamp(cardRect.top + 18, cardRect.bottom - 18),
          )
        : Offset(
            anchorRect.center.dx.clamp(cardRect.left + 20, cardRect.right - 20),
            cardRect.top,
          );

    final elbow = cardOnRight
        ? Offset((start.dx + end.dx) * 0.5, start.dy)
        : Offset(start.dx, (start.dy + end.dy) * 0.5);

    final linePaint = Paint()
      ..color = color.withValues(alpha: 0.78 * progress)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..isAntiAlias = true;

    // Hollow drafting locator circle at link anchor.
    canvas.drawCircle(start, 3.0, linePaint);

    // Draw progressive polyline from start -> elbow -> end.
    final full = Path()
      ..moveTo(start.dx + (cardOnRight ? 3.0 : 0.0), start.dy)
      ..lineTo(elbow.dx, elbow.dy)
      ..lineTo(end.dx, end.dy);

    for (final metric in full.computeMetrics()) {
      final partial = metric.extractPath(0, metric.length * progress);
      canvas.drawPath(partial, linePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _BlueprintLeaderPainter oldDelegate) =>
      oldDelegate.anchorRect != anchorRect ||
      oldDelegate.cardRect != cardRect ||
      oldDelegate.color != color ||
      (oldDelegate.progress - progress).abs() > 0.005;
}

class _BlueprintLinkCard extends StatelessWidget {
  const _BlueprintLinkCard({
    required this.anchor,
    required this.pinned,
    required this.copied,
    required this.normalizedPointer,
    required this.onPointerShift,
    required this.onPointerExit,
    required this.onTogglePin,
    required this.onClose,
    required this.onCopy,
    required this.onOpen,
  });

  final LinkTapAnchor anchor;
  final bool pinned;
  final bool copied;
  final Offset normalizedPointer;
  final ValueChanged<Offset> onPointerShift;
  final VoidCallback onPointerExit;
  final VoidCallback onTogglePin;
  final VoidCallback onClose;
  final VoidCallback onCopy;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final uri = anchor.uri;
    final host = uri.host.isEmpty ? uri.scheme : uri.host;
    final pathDisplay = uri.path.isEmpty ? '/' : uri.path;
    final queryCount = uri.queryParameters.length;

    // Subtle specular sheen & border shift ONLY on outer shell; text and
    // interactive hitboxes remain 100% flat and razor-sharp.
    final sheenAlignment = Alignment(
      (normalizedPointer.dx * 1.4).clamp(-1.0, 1.0),
      (normalizedPointer.dy * 1.4).clamp(-1.0, 1.0),
    );
    final hasHover = normalizedPointer != Offset.zero;

    return MouseRegion(
      onHover: (event) {
        final box = context.findRenderObject() as RenderBox?;
        if (box == null || !box.hasSize) return;
        final nx = ((event.localPosition.dx / box.size.width) * 2) - 1;
        final ny = ((event.localPosition.dy / box.size.height) * 2) - 1;
        onPointerShift(Offset(nx.clamp(-1.0, 1.0), ny.clamp(-1.0, 1.0)));
      },
      onExit: (_) => onPointerExit(),
      child: RepaintBoundary(
        child: Stack(
          children: <Widget>[
            // Shell plate with crisp drafting registration marks & subtle sheen.
            Positioned.fill(
              child: CustomPaint(
                painter: _CardRegistrationPainter(
                  borderColor: hasHover
                      ? palette.blueprintLine
                      : palette.hairline,
                  markColor: palette.blueprintLine,
                  fillColor: palette.elevated,
                  sheenAlignment: hasHover ? sheenAlignment : null,
                  sheenColor: palette.linkText.withValues(
                    alpha: palette.isDark ? 0.08 : 0.05,
                  ),
                ),
              ),
            ),
            // Flat, razor-sharp typography and controls.
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(
                        Icons.public_rounded,
                        size: 13,
                        color: palette.linkText,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          host.toUpperCase(),
                          overflow: TextOverflow.ellipsis,
                          style: palette.monoStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w500,
                            color: palette.textSecondary,
                          ),
                        ),
                      ),
                      _CardIconButton(
                        tooltip: pinned ? 'Unpin detail card' : 'Pin detail card',
                        icon: pinned
                            ? Icons.push_pin_rounded
                            : Icons.push_pin_outlined,
                        active: pinned,
                        onPressed: onTogglePin,
                      ),
                      const SizedBox(width: 2),
                      _CardIconButton(
                        tooltip: 'Close (Esc)',
                        icon: Icons.close_rounded,
                        onPressed: onClose,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Divider(height: 1, color: palette.hairline),
                  const SizedBox(height: 10),
                  Text(
                    anchor.label.isEmpty ? host : anchor.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: palette.proseStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: palette.codeBg,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: palette.hairline),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            _SpecCell(
                              label: 'SCHEME',
                              value: uri.scheme.isEmpty ? 'https' : uri.scheme,
                            ),
                            const SizedBox(width: 14),
                            _SpecCell(
                              label: 'QUERY',
                              value: queryCount == 0
                                  ? 'none'
                                  : '$queryCount param${queryCount > 1 ? 's' : ''}',
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          pathDisplay,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: palette.monoStyle(
                            fontSize: 11,
                            color: palette.textSecondary,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: <Widget>[
                      FilledButton.icon(
                        onPressed: onOpen,
                        icon: const Icon(Icons.open_in_new_rounded, size: 13),
                        label: const Text('Open'),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 6,
                          ),
                          minimumSize: const Size(0, 28),
                          textStyle: palette.proseStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: onCopy,
                        icon: Icon(
                          copied ? Icons.check_rounded : Icons.copy_rounded,
                          size: 13,
                        ),
                        label: Text(copied ? 'Copied' : 'Copy URL'),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          minimumSize: const Size(0, 28),
                          side: BorderSide(color: palette.hairline),
                          textStyle: palette.proseStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SpecCell extends StatelessWidget {
  const _SpecCell({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: palette.monoStyle(fontSize: 9.5, color: palette.textMuted),
        ),
        Text(
          value,
          style: palette.monoStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            color: palette.linkText,
          ),
        ),
      ],
    );
  }
}

class _CardIconButton extends StatelessWidget {
  const _CardIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.active = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(5),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(
            icon,
            size: 14,
            color: active ? palette.accent : palette.textMuted,
          ),
        ),
      ),
    );
  }
}

class _CardRegistrationPainter extends CustomPainter {
  const _CardRegistrationPainter({
    required this.borderColor,
    required this.markColor,
    required this.fillColor,
    required this.sheenAlignment,
    required this.sheenColor,
  });

  final Color borderColor;
  final Color markColor;
  final Color fillColor;
  final Alignment? sheenAlignment;
  final Color sheenColor;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(8));

    // Soft elevation shadow.
    canvas.drawShadow(
      Path()..addRRect(rrect),
      const Color(0x55000000),
      14,
      false,
    );

    // Card plate fill.
    canvas.drawRRect(rrect, Paint()..color = fillColor);

    // Optional specular coating sheen reacting to pointer hover.
    if (sheenAlignment != null) {
      final gradient = RadialGradient(
        center: sheenAlignment!,
        radius: 0.95,
        colors: <Color>[sheenColor, sheenColor.withValues(alpha: 0.0)],
      );
      canvas.drawRRect(
        rrect,
        Paint()..shader = gradient.createShader(rect),
      );
    }

    // Crisp 1px drafting border.
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    // Two subtle engineering crosshair registration marks at top-left & bottom-right.
    final markPaint = Paint()
      ..color = markColor.withValues(alpha: 0.65)
      ..strokeWidth = 0.9;
    void drawCross(Offset c) {
      canvas.drawLine(Offset(c.dx - 3, c.dy), Offset(c.dx + 3, c.dy), markPaint);
      canvas.drawLine(Offset(c.dx, c.dy - 3), Offset(c.dx, c.dy + 3), markPaint);
    }

    drawCross(const Offset(5, 5));
    drawCross(Offset(size.width - 5, size.height - 5));
  }

  @override
  bool shouldRepaint(covariant _CardRegistrationPainter oldDelegate) =>
      oldDelegate.borderColor != borderColor ||
      oldDelegate.fillColor != fillColor ||
      oldDelegate.sheenAlignment != sheenAlignment;
}
