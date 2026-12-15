import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

const double _kStartLineVerticalThreshold = 3.0;
const double _kBlockGapNewlineThreshold = 3.0;

/// Safely extracts the first global bounding box of [selectable] without
/// throwing when a sliver child has not completed layout yet.
Rect? _firstGlobalRect(Selectable selectable) {
  try {
    final boxes = selectable.boundingBoxes;
    if (boxes.isEmpty) return null;
    final rect = MatrixUtils.transformRect(
      selectable.getTransformTo(null),
      boxes.first,
    );
    return rect.isFinite ? rect : null;
  } catch (_) {
    return null;
  }
}

/// Safely extracts the last global bounding box of [selectable].
Rect? _lastGlobalRect(Selectable selectable) {
  try {
    final boxes = selectable.boundingBoxes;
    if (boxes.isEmpty) return null;
    final rect = MatrixUtils.transformRect(
      selectable.getTransformTo(null),
      boxes.last,
    );
    return rect.isFinite ? rect : null;
  } catch (_) {
    return null;
  }
}

/// Reading-order comparator using each [Selectable]'s **first** line rect
/// (`boundingBoxes.first`) rather than the union of all wrapped lines.
///
/// Flutter's default `_compareScreenOrder` expands all `boundingBoxes` of a
/// multi-line `_SelectableFragment` into one union rect whose `left` drops to
/// `0` when the fragment wraps to line 2. Any inline `WidgetSpan` chip on line
/// 1 then falls inside that union vertically with a larger `left`, causing
/// Flutter to sort the chip *after* the rest of the paragraph during copy/quote.
/// Comparing `boundingBoxes.first` keeps inline chips and wrapped trailing runs
/// strictly in natural reading order.
int compareSelectablesByStartLine(Selectable a, Selectable b) {
  if (identical(a, b)) return 0;
  final rectA = _firstGlobalRect(a);
  final rectB = _firstGlobalRect(b);
  if (rectA == null && rectB == null) return 0;
  if (rectA == null) return 1;
  if (rectB == null) return -1;

  final overlapsVertically =
      (rectA.top - rectB.top < _kStartLineVerticalThreshold &&
          rectA.bottom - rectB.bottom > -_kStartLineVerticalThreshold) ||
      (rectB.top - rectA.top < _kStartLineVerticalThreshold &&
          rectB.bottom - rectA.bottom > -_kStartLineVerticalThreshold);
  if (!overlapsVertically) {
    if ((rectA.top - rectB.top).abs() > _kStartLineVerticalThreshold) {
      return rectA.top > rectB.top ? 1 : -1;
    }
    if ((rectA.bottom - rectB.bottom).abs() > 0.5) {
      return rectA.bottom > rectB.bottom ? 1 : -1;
    }
  }
  if ((rectA.left - rectB.left).abs() > 0.5) {
    return rectA.left > rectB.left ? 1 : -1;
  }
  return rectA.right.compareTo(rectB.right);
}

/// Makes an inline interactive chip (`file://` pill, web URL chip, custom
/// bullet dot) participate seamlessly in an ancestor [SelectionArea]:
///
/// - Paints a rounded selection highlight matching [borderRadius] using the
///   ambient [DefaultSelectionStyle.selectionColor].
/// - Yields [selectedText] on Copy / Quote without losing filenames or URLs.
/// - Disables nested selection inside [child] so inner `Text` labels never
///   double-register or fragment the chip.
/// - Preserves [child]'s own pointer cursor (e.g. `SystemMouseCursors.click`)
///   and tap gestures.
final class SelectableInlineChip extends StatelessWidget {
  const SelectableInlineChip({
    super.key,
    required this.selectedText,
    required this.child,
    this.borderRadius = 5.0,
    this.highlightPadding = EdgeInsets.zero,
  });

  final String selectedText;
  final Widget child;
  final double borderRadius;
  final EdgeInsets highlightPadding;

  @override
  Widget build(BuildContext context) {
    final registrar = SelectionContainer.maybeOf(context);
    if (registrar == null) {
      return child;
    }
    final selectionColor =
        DefaultSelectionStyle.of(context).selectionColor ??
        DefaultSelectionStyle.defaultColor;
    return _SelectableInlineChipRenderWidget(
      registrar: registrar,
      selectedText: selectedText,
      selectionColor: selectionColor,
      borderRadius: borderRadius,
      highlightPadding: highlightPadding,
      child: SelectionContainer.disabled(child: child),
    );
  }
}

final class _SelectableInlineChipRenderWidget
    extends SingleChildRenderObjectWidget {
  const _SelectableInlineChipRenderWidget({
    required this.registrar,
    required this.selectedText,
    required this.selectionColor,
    required this.borderRadius,
    required this.highlightPadding,
    required super.child,
  });

  final SelectionRegistrar registrar;
  final String selectedText;
  final Color selectionColor;
  final double borderRadius;
  final EdgeInsets highlightPadding;

  @override
  _RenderSelectableInlineChip createRenderObject(BuildContext context) =>
      _RenderSelectableInlineChip(
        registrar,
        selectedText,
        selectionColor,
        borderRadius,
        highlightPadding,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSelectableInlineChip renderObject,
  ) {
    renderObject
      ..registrar = registrar
      ..selectedText = selectedText
      ..selectionColor = selectionColor
      ..borderRadius = borderRadius
      ..highlightPadding = highlightPadding;
  }
}

final class _RenderSelectableInlineChip extends RenderProxyBox
    with Selectable, SelectionRegistrant {
  _RenderSelectableInlineChip(
    SelectionRegistrar registrar,
    this._selectedText,
    this._selectionColor,
    this._borderRadius,
    this._highlightPadding,
  ) : _geometry = ValueNotifier<SelectionGeometry>(_noSelection) {
    this.registrar = registrar;
    _geometry.addListener(markNeedsPaint);
  }

  static const SelectionGeometry _noSelection = SelectionGeometry(
    status: SelectionStatus.none,
    hasContent: true,
  );

  final ValueNotifier<SelectionGeometry> _geometry;
  String _selectedText;
  Color _selectionColor;
  double _borderRadius;
  EdgeInsets _highlightPadding;
  Offset? _start;
  Offset? _end;
  LayerLink? _startHandle;
  LayerLink? _endHandle;

  set selectedText(String value) {
    if (_selectedText == value) return;
    _selectedText = value;
  }

  set selectionColor(Color value) {
    if (_selectionColor == value) return;
    _selectionColor = value;
    markNeedsPaint();
  }

  set borderRadius(double value) {
    if (_borderRadius == value) return;
    _borderRadius = value;
    markNeedsPaint();
  }

  set highlightPadding(EdgeInsets value) {
    if (_highlightPadding == value) return;
    _highlightPadding = value;
    markNeedsPaint();
  }

  @override
  void addListener(VoidCallback listener) => _geometry.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _geometry.removeListener(listener);

  @override
  SelectionGeometry get value => _geometry.value;

  @override
  List<Rect> get boundingBoxes =>
      hasSize ? <Rect>[paintBounds] : const <Rect>[];

  Rect _highlightRect() => Rect.fromLTRB(
    -_highlightPadding.left,
    -_highlightPadding.top,
    size.width + _highlightPadding.right,
    size.height + _highlightPadding.bottom,
  );

  void _updateGeometry() {
    if (!hasSize || _start == null || _end == null) {
      _geometry.value = _noSelection;
      return;
    }
    final boxRect = Rect.fromLTWH(0, 0, size.width, size.height);
    final selRect = Rect.fromPoints(_start!, _end!);
    if (boxRect.intersect(selRect).isEmpty) {
      _geometry.value = _noSelection;
      return;
    }
    final highlight = _highlightRect();
    final firstPoint = SelectionPoint(
      localPosition: highlight.bottomLeft,
      lineHeight: highlight.height,
      handleType: TextSelectionHandleType.left,
    );
    final secondPoint = SelectionPoint(
      localPosition: highlight.bottomRight,
      lineHeight: highlight.height,
      handleType: TextSelectionHandleType.right,
    );
    final bool isReversed;
    if (_start!.dy > _end!.dy) {
      isReversed = true;
    } else if (_start!.dy < _end!.dy) {
      isReversed = false;
    } else {
      isReversed = _start!.dx > _end!.dx;
    }
    _geometry.value = SelectionGeometry(
      status: SelectionStatus.uncollapsed,
      hasContent: true,
      startSelectionPoint: isReversed ? secondPoint : firstPoint,
      endSelectionPoint: isReversed ? firstPoint : secondPoint,
      selectionRects: <Rect>[highlight],
    );
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    if (!attached || !hasSize) {
      if (event.type == SelectionEventType.clear) {
        _start = _end = null;
        _geometry.value = _noSelection;
      }
      return SelectionResult.none;
    }
    var result = SelectionResult.none;
    switch (event.type) {
      case SelectionEventType.startEdgeUpdate:
      case SelectionEventType.endEdgeUpdate:
        final boxRect = Rect.fromLTWH(0, 0, size.width, size.height);
        final point = globalToLocal(
          (event as SelectionEdgeUpdateEvent).globalPosition,
        );
        final adjusted = SelectionUtils.adjustDragOffset(boxRect, point);
        if (event.type == SelectionEventType.startEdgeUpdate) {
          _start = adjusted;
        } else {
          _end = adjusted;
        }
        result = SelectionUtils.getResultBasedOnRect(boxRect, point);
      case SelectionEventType.clear:
        _start = _end = null;
      case SelectionEventType.selectAll:
      case SelectionEventType.selectWord:
      case SelectionEventType.selectParagraph:
        _start = Offset.zero;
        _end = Offset.infinite;
      case SelectionEventType.granularlyExtendSelection:
        result = SelectionResult.end;
        final extend = event as GranularlyExtendSelectionEvent;
        if (_start == null || _end == null) {
          if (extend.forward) {
            _start = _end = Offset.zero;
          } else {
            _start = _end = Offset.infinite;
          }
        }
        final next = extend.forward ? Offset.infinite : Offset.zero;
        if (extend.isEnd) {
          if (next == _end) {
            result = extend.forward
                ? SelectionResult.next
                : SelectionResult.previous;
          }
          _end = next;
        } else {
          if (next == _start) {
            result = extend.forward
                ? SelectionResult.next
                : SelectionResult.previous;
          }
          _start = next;
        }
      case SelectionEventType.directionallyExtendSelection:
        result = SelectionResult.end;
        final extend = event as DirectionallyExtendSelectionEvent;
        final horizontalX = globalToLocal(Offset(extend.dx, 0)).dx;
        final Offset next;
        final bool forward;
        switch (extend.direction) {
          case SelectionExtendDirection.backward:
          case SelectionExtendDirection.previousLine:
            forward = false;
            _start ??= Offset.infinite;
            _end ??= Offset.infinite;
            next =
                (extend.direction == SelectionExtendDirection.previousLine ||
                    horizontalX < 0)
                ? Offset.zero
                : Offset.infinite;
          case SelectionExtendDirection.nextLine:
          case SelectionExtendDirection.forward:
            forward = true;
            _start ??= Offset.zero;
            _end ??= Offset.zero;
            next =
                (extend.direction == SelectionExtendDirection.nextLine ||
                    horizontalX > size.width)
                ? Offset.infinite
                : Offset.zero;
        }
        if (extend.isEnd) {
          if (next == _end) {
            result = forward ? SelectionResult.next : SelectionResult.previous;
          }
          _end = next;
        } else {
          if (next == _start) {
            result = forward ? SelectionResult.next : SelectionResult.previous;
          }
          _start = next;
        }
    }
    _updateGeometry();
    return result;
  }

  @override
  SelectedContent? getSelectedContent() =>
      value.hasSelection ? SelectedContent(plainText: _selectedText) : null;

  @override
  SelectedContentRange? getSelection() => value.hasSelection
      ? const SelectedContentRange(startOffset: 0, endOffset: 1)
      : null;

  @override
  int get contentLength => 1;

  @override
  void pushHandleLayers(LayerLink? startHandle, LayerLink? endHandle) {
    if (_startHandle == startHandle && _endHandle == endHandle) return;
    _startHandle = startHandle;
    _endHandle = endHandle;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (!_geometry.value.hasSelection || !hasSize) return;
    final paint = Paint()
      ..style = PaintingStyle.fill
      ..color = _selectionColor;
    final rect = _highlightRect().shift(offset);
    if (_borderRadius > 0) {
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(_borderRadius)),
        paint,
      );
    } else {
      context.canvas.drawRect(rect, paint);
    }
    if (_startHandle != null && value.startSelectionPoint != null) {
      context.pushLayer(
        LeaderLayer(
          link: _startHandle!,
          offset: offset + value.startSelectionPoint!.localPosition,
        ),
        (PaintingContext _, Offset _) {},
        Offset.zero,
      );
    }
    if (_endHandle != null && value.endSelectionPoint != null) {
      context.pushLayer(
        LeaderLayer(
          link: _endHandle!,
          offset: offset + value.endSelectionPoint!.localPosition,
        ),
        (PaintingContext _, Offset _) {},
        Offset.zero,
      );
    }
  }

  @override
  void dispose() {
    _geometry.dispose();
    _startHandle = null;
    _endHandle = null;
    super.dispose();
  }
}

/// Metadata identifying a single transcript row registered in
/// [TranscriptSelectionDelegate].
@immutable
final class TranscriptEntrySelectionMeta {
  const TranscriptEntrySelectionMeta({
    required this.entryIndex,
    required this.entryId,
    required this.turnIndex,
    this.agentId,
    this.isAssistantMessage = false,
  });

  final int entryIndex;
  final String entryId;
  final int turnIndex;
  final String? agentId;
  final bool isAssistantMessage;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TranscriptEntrySelectionMeta &&
          other.entryIndex == entryIndex &&
          other.entryId == entryId &&
          other.turnIndex == turnIndex &&
          other.agentId == agentId &&
          other.isAssistantMessage == isAssistantMessage;

  @override
  int get hashCode =>
      Object.hash(entryIndex, entryId, turnIndex, agentId, isAssistantMessage);
}

/// Shared base for [TranscriptEntrySelectionDelegate] and
/// [TranscriptSelectionDelegate].
///
/// Mirrors Flutter's `StaticSelectionContainerDelegate` edge-event synthesis so
/// dragging across sibling paragraphs or across multiple transcript entries
/// always supplies both start and end edge events to newly entered children,
/// while intentionally **omitting** `StaticSelectionContainerDelegate`'s
/// viewport-coordinate replay inside `didChangeSelectables()` so scrolling a
/// settled selection never jumps onto newly built sliver rows.
abstract class _ScrollSafeSelectionContainerDelegate
    extends MultiSelectableSelectionContainerDelegate {
  final Set<Selectable> _hasReceivedStartEvent = <Selectable>{};
  final Set<Selectable> _hasReceivedEndEvent = <Selectable>{};
  Offset? _lastStartEdgeGlobalPosition;
  Offset? _lastEndEdgeGlobalPosition;

  void _recordEdgeEvent(Selectable selectable, {bool? forEnd}) {
    switch (forEnd) {
      case true:
        _hasReceivedEndEvent.add(selectable);
      case false:
        _hasReceivedStartEvent.add(selectable);
      case null:
        _hasReceivedStartEvent.add(selectable);
        _hasReceivedEndEvent.add(selectable);
    }
  }

  void _clearEdgeStateFor(Selectable selectable) {
    _hasReceivedStartEvent.remove(selectable);
    _hasReceivedEndEvent.remove(selectable);
  }

  void _clearAllEdgeState() {
    _hasReceivedStartEvent.clear();
    _hasReceivedEndEvent.clear();
    _lastStartEdgeGlobalPosition = null;
    _lastEndEdgeGlobalPosition = null;
  }

  void _recordBoundarySelection() {
    if (currentSelectionStartIndex == -1 ||
        currentSelectionEndIndex == -1 ||
        selectables.isEmpty) {
      return;
    }
    final lo = math
        .min(currentSelectionStartIndex, currentSelectionEndIndex)
        .clamp(0, selectables.length - 1);
    final hi = math
        .max(currentSelectionStartIndex, currentSelectionEndIndex)
        .clamp(0, selectables.length - 1);
    for (var i = lo; i <= hi; i++) {
      _recordEdgeEvent(selectables[i]);
    }
  }

  @override
  void remove(Selectable selectable) {
    _clearEdgeStateFor(selectable);
    super.remove(selectable);
  }

  @override
  SelectionResult handleSelectionEdgeUpdate(SelectionEdgeUpdateEvent event) {
    if (event.type == SelectionEventType.endEdgeUpdate) {
      _lastEndEdgeGlobalPosition = event.globalPosition;
    } else {
      _lastStartEdgeGlobalPosition = event.globalPosition;
    }
    return super.handleSelectionEdgeUpdate(event);
  }

  @override
  SelectionResult handleClearSelection(ClearSelectionEvent event) {
    _clearAllEdgeState();
    return super.handleClearSelection(event);
  }

  @override
  SelectionResult handleSelectAll(SelectAllSelectionEvent event) {
    final result = super.handleSelectAll(event);
    _recordBoundarySelection();
    return result;
  }

  @override
  SelectionResult handleSelectWord(SelectWordSelectionEvent event) {
    final result = super.handleSelectWord(event);
    _recordBoundarySelection();
    return result;
  }

  @override
  SelectionResult handleSelectParagraph(SelectParagraphSelectionEvent event) {
    final result = super.handleSelectParagraph(event);
    _recordBoundarySelection();
    return result;
  }

  @override
  SelectionResult dispatchSelectionEventToChild(
    Selectable selectable,
    SelectionEvent event,
  ) {
    switch (event.type) {
      case SelectionEventType.startEdgeUpdate:
        _recordEdgeEvent(selectable, forEnd: false);
        ensureChildUpdated(selectable);
      case SelectionEventType.endEdgeUpdate:
        _recordEdgeEvent(selectable, forEnd: true);
        ensureChildUpdated(selectable);
      case SelectionEventType.clear:
        _clearEdgeStateFor(selectable);
      case SelectionEventType.selectAll:
      case SelectionEventType.selectWord:
      case SelectionEventType.selectParagraph:
        break;
      case SelectionEventType.granularlyExtendSelection:
      case SelectionEventType.directionallyExtendSelection:
        _recordEdgeEvent(selectable);
        ensureChildUpdated(selectable);
    }
    return super.dispatchSelectionEventToChild(selectable, event);
  }

  @override
  void ensureChildUpdated(Selectable selectable) {
    if (_lastEndEdgeGlobalPosition != null &&
        _hasReceivedEndEvent.add(selectable)) {
      final synthesized = SelectionEdgeUpdateEvent.forEnd(
        globalPosition: _lastEndEdgeGlobalPosition!,
      );
      if (currentSelectionEndIndex == -1) {
        handleSelectionEdgeUpdate(synthesized);
      }
      selectable.dispatchSelectionEvent(synthesized);
    }
    if (_lastStartEdgeGlobalPosition != null &&
        _hasReceivedStartEvent.add(selectable)) {
      final synthesized = SelectionEdgeUpdateEvent.forStart(
        globalPosition: _lastStartEdgeGlobalPosition!,
      );
      if (currentSelectionStartIndex == -1) {
        handleSelectionEdgeUpdate(synthesized);
      }
      selectable.dispatchSelectionEvent(synthesized);
    }
  }

  @override
  void didChangeSelectables() {
    final currentSet = selectables.toSet();
    _hasReceivedStartEvent.removeWhere((s) => !currentSet.contains(s));
    _hasReceivedEndEvent.removeWhere((s) => !currentSet.contains(s));
    super.didChangeSelectables();
  }

  @override
  void dispose() {
    _clearAllEdgeState();
    super.dispose();
  }
}

/// Per-entry (and standalone Markdown) selection container delegate.
///
/// Uses [compareSelectablesByStartLine] to keep inline `WidgetSpan` chips in
/// exact reading order within wrapped paragraphs, and inserts clean `\n` breaks
/// between distinct vertical blocks when copying without injecting spurious
/// newlines between inline fragments on the same line.
final class TranscriptEntrySelectionDelegate
    extends _ScrollSafeSelectionContainerDelegate {
  @override
  Comparator<Selectable> get compareOrder => compareSelectablesByStartLine;

  @override
  SelectedContent? getSelectedContent() {
    final pieces = <(Selectable, String)>[];
    for (final selectable in selectables) {
      final data = selectable.getSelectedContent();
      if (data != null && data.plainText.isNotEmpty) {
        pieces.add((selectable, data.plainText));
      }
    }
    if (pieces.isEmpty) return null;
    final buffer = StringBuffer();
    Rect? prevLastRect;
    String prevText = '';
    for (var i = 0; i < pieces.length; i++) {
      final (selectable, text) = pieces[i];
      final currFirstRect = _firstGlobalRect(selectable);
      if (i > 0 &&
          !prevText.endsWith('\n') &&
          !text.startsWith('\n') &&
          prevLastRect != null &&
          currFirstRect != null &&
          prevLastRect.bottom + _kBlockGapNewlineThreshold <
              currFirstRect.top) {
        buffer.write('\n');
      }
      buffer.write(text);
      prevText = text;
      prevLastRect = _lastGlobalRect(selectable) ?? currFirstRect;
    }
    return SelectedContent(plainText: buffer.toString());
  }
}

/// Root selection delegate for [TranscriptView]'s unified `SelectionArea`.
///
/// Key invariants:
/// 1. **Logical `entryIndex` ordering**: overrides [compareOrder] using each
///    registered row's [TranscriptEntrySelectionMeta.entryIndex] instead of
///    calling `getTransformTo`/`boundingBoxes` on sliver children. This
///    eliminates `flutter/flutter#143678` (`!debugNeedsLayout` crashes during
///    rapid streaming / sliver recycling) and works cleanly across dual-sliver
///    bottom-anchored `CustomScrollView` layouts.
/// 2. **Dynamic KeepAlive range**: publishes `[minEntryIndex, maxEntryIndex]`
///    via [activeEntryRangeNotifier] so only rows spanned by an active
///    cross-message selection stay alive while scrolling, releasing them
///    immediately once selection clears.
/// 3. **Clean cross-entry copy**: joins selected text from distinct transcript
///    entries with `\n\n`.
final class TranscriptSelectionDelegate
    extends _ScrollSafeSelectionContainerDelegate {
  final Map<Selectable, TranscriptEntrySelectionMeta> _metaBySelectable =
      <Selectable, TranscriptEntrySelectionMeta>{};

  /// Active `[minEntryIndex, maxEntryIndex]` spanned by the current selection,
  /// or `null` when nothing is selected.
  final ValueNotifier<(int, int)?> activeEntryRangeNotifier =
      ValueNotifier<(int, int)?>(null);

  bool _rangeUpdateScheduled = false;
  bool _disposed = false;

  /// Creates a lightweight proxy registrar that binds a row's
  /// [SelectionContainer] to [meta] inside this root delegate.
  SelectionRegistrar registrarForEntry(TranscriptEntrySelectionMeta meta) =>
      _IndexedEntrySelectionRegistrar(this, meta);

  void _registerSelectable(
    Selectable selectable,
    TranscriptEntrySelectionMeta meta,
  ) {
    _metaBySelectable[selectable] = meta;
    add(selectable);
  }

  void _unregisterSelectable(Selectable selectable) {
    remove(selectable);
    _metaBySelectable.remove(selectable);
  }

  void _updateMeta(Selectable selectable, TranscriptEntrySelectionMeta meta) {
    _metaBySelectable[selectable] = meta;
  }

  @override
  Comparator<Selectable> get compareOrder => _compareEntries;

  int _compareEntries(Selectable a, Selectable b) {
    if (identical(a, b)) return 0;
    final metaA = _metaBySelectable[a];
    final metaB = _metaBySelectable[b];
    if (metaA != null && metaB != null) {
      return metaA.entryIndex.compareTo(metaB.entryIndex);
    }
    return compareSelectablesByStartLine(a, b);
  }

  @override
  SelectionResult dispatchSelectionEvent(SelectionEvent event) {
    final result = super.dispatchSelectionEvent(event);
    _scheduleActiveRangeSync();
    return result;
  }

  @override
  void didChangeSelectables() {
    super.didChangeSelectables();
    _scheduleActiveRangeSync();
  }

  /// Metadata for all currently selected entries, in logical transcript order.
  List<TranscriptEntrySelectionMeta> get selectedEntryMetas {
    if (currentSelectionStartIndex == -1 ||
        currentSelectionEndIndex == -1 ||
        selectables.isEmpty) {
      return const <TranscriptEntrySelectionMeta>[];
    }
    final lo = math
        .min(currentSelectionStartIndex, currentSelectionEndIndex)
        .clamp(0, selectables.length - 1);
    final hi = math
        .max(currentSelectionStartIndex, currentSelectionEndIndex)
        .clamp(0, selectables.length - 1);
    final metas = <TranscriptEntrySelectionMeta>[];
    for (var i = lo; i <= hi; i++) {
      final sel = selectables[i];
      if (!sel.value.hasSelection) continue;
      final meta = _metaBySelectable[sel];
      if (meta != null) metas.add(meta);
    }
    return metas;
  }

  /// Primary selected entry metadata (prefers the first selected assistant
  /// message when quoting across mixed entries so turn attribution stays exact).
  TranscriptEntrySelectionMeta? get primarySelectedEntryMeta {
    final metas = selectedEntryMetas;
    if (metas.isEmpty) return null;
    for (final m in metas) {
      if (m.isAssistantMessage) return m;
    }
    return metas.first;
  }

  void _scheduleActiveRangeSync() {
    if (_disposed || _rangeUpdateScheduled) return;
    _rangeUpdateScheduled = true;
    scheduleMicrotask(() {
      _rangeUpdateScheduled = false;
      if (_disposed) return;
      final nextRange = _computeActiveEntryIndexRange();
      if (activeEntryRangeNotifier.value != nextRange) {
        activeEntryRangeNotifier.value = nextRange;
      }
    });
  }

  (int, int)? _computeActiveEntryIndexRange() {
    if (currentSelectionStartIndex == -1 ||
        currentSelectionEndIndex == -1 ||
        selectables.isEmpty) {
      return null;
    }
    final lo = math
        .min(currentSelectionStartIndex, currentSelectionEndIndex)
        .clamp(0, selectables.length - 1);
    final hi = math
        .max(currentSelectionStartIndex, currentSelectionEndIndex)
        .clamp(0, selectables.length - 1);
    int? minEntry;
    int? maxEntry;
    for (var i = lo; i <= hi; i++) {
      final meta = _metaBySelectable[selectables[i]];
      if (meta == null) continue;
      minEntry = minEntry == null
          ? meta.entryIndex
          : math.min(minEntry, meta.entryIndex);
      maxEntry = maxEntry == null
          ? meta.entryIndex
          : math.max(maxEntry, meta.entryIndex);
    }
    if (minEntry == null || maxEntry == null) return null;
    return (minEntry, maxEntry);
  }

  @override
  SelectedContent? getSelectedContent() {
    final parts = <String>[];
    for (final selectable in selectables) {
      final data = selectable.getSelectedContent();
      if (data != null && data.plainText.isNotEmpty) {
        parts.add(data.plainText);
      }
    }
    if (parts.isEmpty) return null;
    return SelectedContent(plainText: parts.join('\n\n'));
  }

  @override
  void dispose() {
    _disposed = true;
    _metaBySelectable.clear();
    activeEntryRangeNotifier.dispose();
    super.dispose();
  }
}

final class _IndexedEntrySelectionRegistrar implements SelectionRegistrar {
  _IndexedEntrySelectionRegistrar(this.parent, this._meta);

  final TranscriptSelectionDelegate parent;
  TranscriptEntrySelectionMeta _meta;
  Selectable? _registered;

  void updateMeta(TranscriptEntrySelectionMeta next) {
    _meta = next;
    final registered = _registered;
    if (registered != null) {
      parent._updateMeta(registered, next);
    }
  }

  @override
  void add(Selectable selectable) {
    _registered = selectable;
    parent._registerSelectable(selectable, _meta);
  }

  @override
  void remove(Selectable selectable) {
    if (identical(_registered, selectable)) {
      _registered = null;
    }
    parent._unregisterSelectable(selectable);
  }
}

/// Wraps one transcript row inside [TranscriptView] so it registers into
/// [rootDelegate] with its logical [meta] and dynamically stays alive while
/// spanned by an active cross-message selection.
final class TranscriptEntrySelectionScope extends StatefulWidget {
  const TranscriptEntrySelectionScope({
    super.key,
    required this.rootDelegate,
    required this.meta,
    required this.child,
  });

  final TranscriptSelectionDelegate rootDelegate;
  final TranscriptEntrySelectionMeta meta;
  final Widget child;

  @override
  State<TranscriptEntrySelectionScope> createState() =>
      _TranscriptEntrySelectionScopeState();
}

final class _TranscriptEntrySelectionScopeState
    extends State<TranscriptEntrySelectionScope>
    with AutomaticKeepAliveClientMixin<TranscriptEntrySelectionScope> {
  late final TranscriptEntrySelectionDelegate _entryDelegate;
  late _IndexedEntrySelectionRegistrar _entryRegistrar;
  bool _keepAlive = false;

  @override
  void initState() {
    super.initState();
    _entryDelegate = TranscriptEntrySelectionDelegate();
    _entryRegistrar = _IndexedEntrySelectionRegistrar(
      widget.rootDelegate,
      widget.meta,
    );
    widget.rootDelegate.activeEntryRangeNotifier.addListener(
      _syncKeepAliveFromRange,
    );
    _keepAlive = _isInActiveRange(
      widget.rootDelegate.activeEntryRangeNotifier.value,
    );
  }

  @override
  void didUpdateWidget(covariant TranscriptEntrySelectionScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rootDelegate != widget.rootDelegate) {
      oldWidget.rootDelegate.activeEntryRangeNotifier.removeListener(
        _syncKeepAliveFromRange,
      );
      _entryRegistrar = _IndexedEntrySelectionRegistrar(
        widget.rootDelegate,
        widget.meta,
      );
      widget.rootDelegate.activeEntryRangeNotifier.addListener(
        _syncKeepAliveFromRange,
      );
    } else if (oldWidget.meta != widget.meta) {
      _entryRegistrar.updateMeta(widget.meta);
    }
    _syncKeepAliveFromRange();
  }

  @override
  void dispose() {
    widget.rootDelegate.activeEntryRangeNotifier.removeListener(
      _syncKeepAliveFromRange,
    );
    _entryDelegate.dispose();
    super.dispose();
  }

  bool _isInActiveRange((int, int)? range) =>
      range != null &&
      widget.meta.entryIndex >= range.$1 &&
      widget.meta.entryIndex <= range.$2;

  void _syncKeepAliveFromRange() {
    final next = _isInActiveRange(
      widget.rootDelegate.activeEntryRangeNotifier.value,
    );
    if (next != _keepAlive) {
      _keepAlive = next;
      updateKeepAlive();
    }
  }

  @override
  bool get wantKeepAlive => _keepAlive;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return SelectionContainer(
      registrar: _entryRegistrar,
      delegate: _entryDelegate,
      child: widget.child,
    );
  }
}

/// Inherited marker indicating that descendant transcript rows and markdown
/// blocks are already hosted inside [TranscriptView]'s unified outer
/// `SelectionArea` (so they should register directly instead of creating
/// isolated nested `SelectionArea` / `SelectableText` islands).
final class TranscriptSelectionScope extends InheritedWidget {
  const TranscriptSelectionScope({
    super.key,
    required this.isUnified,
    required super.child,
  });

  final bool isUnified;

  static bool isInsideUnifiedArea(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<TranscriptSelectionScope>()
          ?.isUnified ??
      false;

  @override
  bool updateShouldNotify(covariant TranscriptSelectionScope oldWidget) =>
      oldWidget.isUnified != isUnified;
}
