import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../session/transcript_models.dart';
import '../../../design/polyglot_theme.dart';

/// UI-local interaction coordinator managing transcript scroll anchoring,
/// auto-follow pin lock, phantom-overshoot clamping, and top-of-list history
/// pagination triggers.
///
/// Origin: ADR 0010 (Phase 2a) — extracted from `_TranscriptViewState` to
/// isolate scroll mechanics from widget tree composition.
final class TranscriptScrollCoordinator {
  TranscriptScrollCoordinator({
    required bool Function() isMounted,
    required bool Function() selectionPausesAutoScroll,
  }) : _isMountedCallback = isMounted,
       _selectionPausesAutoScrollCallback = selectionPausesAutoScroll;

  /// Threads longer than this threshold mount with a bottom-anchored
  /// `CustomScrollView` (`anchor: 1.0`) so opening long history sessions
  /// paints the latest turn immediately without laying out every prior row.
  static const int bottomAnchorThreshold = 40;

  /// Distance in logical pixels from `minScrollExtent` within which upward
  /// scrolling automatically triggers older-history pagination.
  static const double autoLoadTopThresholdPx = 400.0;

  final bool Function() _isMountedCallback;
  final bool Function() _selectionPausesAutoScrollCallback;
  final ScrollController controller = ScrollController();

  bool _bottomAnchored = false;
  int _anchorIndex = 0;

  /// Whether streaming updates should keep pinning the viewport to the bottom.
  bool pinnedToBottom = true;

  bool _scrollScheduled = false;
  bool _clampScheduled = false;
  int _programmaticScrollCount = 0;
  double? _lastMaxScrollExtent;
  bool _disposed = false;

  /// Whether the scroll view currently mounts with `anchor: 1.0`.
  bool get bottomAnchored => _bottomAnchored;

  /// Row index at which the bottom-anchored center sliver begins.
  int get anchorIndex => _anchorIndex;

  /// Whether the viewport is currently pinned or within [thresholdPx] of the bottom.
  bool isNearBottom({double thresholdPx = 48.0}) =>
      pinnedToBottom ||
      (controller.hasClients &&
          (controller.position.maxScrollExtent - controller.offset) <=
              thresholdPx);

  /// Recomputes bottom-anchoring state for a thread of [entryCount] display rows.
  void resetAnchorFor({
    required int entryCount,
    required bool hasMoreBefore,
  }) {
    _lastMaxScrollExtent = null;
    if (entryCount > bottomAnchorThreshold || hasMoreBefore) {
      _bottomAnchored = true;
      _anchorIndex = entryCount;
    } else {
      _bottomAnchored = false;
      _anchorIndex = 0;
    }
  }

  /// Shifts [anchorIndex] when older entries are prepended above the center key
  /// so the visible viewport remains anchored in place.
  void shiftAnchorOnPrepend(int prependedCount, int totalRowCount) {
    if (_bottomAnchored && prependedCount > 0) {
      _anchorIndex = (_anchorIndex + prependedCount).clamp(0, totalRowCount);
    }
  }

  /// Clamps [anchorIndex] if the row count shrinks (e.g., after reset or branch prune).
  void clampAnchorTo(int totalRowCount) {
    if (_anchorIndex > totalRowCount) {
      _anchorIndex = totalRowCount;
    }
  }

  /// Re-anchors the center sliver right after [targetRowIndex] for jumping to a
  /// specific row in long bottom-anchored threads.
  void anchorToRow(int targetRowIndex, int totalRowCount) {
    _bottomAnchored = true;
    _anchorIndex = (targetRowIndex + 1).clamp(1, totalRowCount);
  }

  /// Unpins immediately on upward mouse-wheel ticks so auto-scroll never snaps back.
  void onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent && event.scrollDelta.dy < -0.5) {
      pinnedToBottom = false;
    }
  }

  /// Unpins immediately on upward trackpad pan-zoom gestures (macOS).
  void onPointerPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    if (event.panDelta.dy > 0.5) {
      pinnedToBottom = false;
    }
  }

  /// Checks whether the scroll position is within [autoLoadTopThresholdPx] of
  /// the top edge and triggers [onLoadOlder] when eligible.
  void maybeAutoLoadOlderEntries({
    required SessionSnapshot state,
    required Future<void> Function() onLoadOlder,
  }) {
    if (_disposed || !_isMountedCallback() || !controller.hasClients) return;
    if (!state.hasMoreBefore ||
        state.loadingMoreBefore ||
        state.loadMoreError != null) {
      return;
    }
    if (pinnedToBottom && controller.position.maxScrollExtent > 0) {
      return;
    }
    final pos = controller.position;
    final distanceFromTop = pos.pixels - pos.minScrollExtent;
    if (distanceFromTop <= autoLoadTopThresholdPx) {
      unawaited(onLoadOlder());
    }
  }

  /// Processes a scroll notification to maintain [pinnedToBottom] state.
  bool onScrollNotification(
    ScrollNotification notification, {
    VoidCallback? onPositionActivity,
  }) {
    if (notification.depth != 0) return false;
    if (notification is UserScrollNotification) {
      // ScrollDirection.forward moves toward smaller offsets (upward toward
      // older messages); unpin immediately so auto-scroll never snaps back.
      if (notification.direction == ScrollDirection.forward) {
        pinnedToBottom = false;
      }
      return false;
    }
    final isUserDrag = switch (notification) {
      final ScrollUpdateNotification u => u.dragDetails != null,
      final OverscrollNotification o => o.dragDetails != null,
      _ => false,
    };
    if (_programmaticScrollCount > 0 && !isUserDrag) {
      return false;
    }
    final metrics = notification.metrics;
    final distanceFromBottom = metrics.maxScrollExtent - metrics.pixels;
    if (notification is ScrollUpdateNotification) {
      final delta = notification.scrollDelta ?? 0.0;
      if (delta < -0.5) {
        // Any upward scroll (trackpad, mouse wheel, drag, or scrollbar) unpins
        // immediately instead of keeping small upward steps trapped inside a
        // bottom snap band.
        pinnedToBottom = false;
      } else if (delta > 0.5) {
        pinnedToBottom = distanceFromBottom <= 24;
      }
    } else if (notification is OverscrollNotification) {
      if (notification.overscroll < 0) {
        pinnedToBottom = false;
      } else if (notification.overscroll > 0) {
        pinnedToBottom = true;
      }
    }
    onPositionActivity?.call();
    return false;
  }

  /// Processes a metrics change notification to clamp phantom overshoot and
  /// keep pinned viewports tracking bottom growth.
  bool onScrollMetricsNotification(ScrollMetricsNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    final prevMax = _lastMaxScrollExtent;
    _lastMaxScrollExtent = metrics.maxScrollExtent;

    // When a variable-height SliverList lays out its tail row after jumping to
    // an estimated maxScrollExtent, maxScrollExtent can shrink dramatically
    // while `pixels` stays stranded past the real bottom. That phantom
    // overshoot eats upward wheel/trackpad deltas and traps the user at the
    // bottom; clamp immediately whenever we are past maxScrollExtent and not
    // in an active drag.
    if (metrics.pixels > metrics.maxScrollExtent + 1.0 &&
        (pinnedToBottom ||
            (controller.hasClients &&
                controller.position.userScrollDirection ==
                    ScrollDirection.idle))) {
      scheduleClampOvershoot();
      return false;
    }

    if (!pinnedToBottom || _selectionPausesAutoScrollCallback()) return false;
    // Follow only genuine bottom growth (or initial layout), not upward lazy
    // layout shifts of older off-screen messages.
    final bottomGrew =
        prevMax == null || metrics.maxScrollExtent > prevMax + 0.5;
    if (!bottomGrew) return false;
    final distanceFromBottom = metrics.maxScrollExtent - metrics.pixels;
    if (distanceFromBottom > 1.0) {
      scheduleJumpToBottom();
    }
    return false;
  }

  /// Clamps stranded scroll offsets back to `maxScrollExtent` immediately.
  void clampOvershootNow() {
    if (_disposed || !_isMountedCallback() || !controller.hasClients) return;
    final max = controller.position.maxScrollExtent;
    if (controller.offset <= max + 1.0) return;
    _programmaticScrollCount++;
    try {
      controller.jumpTo(max);
    } finally {
      _programmaticScrollCount = math.max(0, _programmaticScrollCount - 1);
    }
  }

  /// Schedules a microtask clamp immediately after post-frame metrics dispatch.
  void scheduleClampOvershoot() {
    if (_clampScheduled) return;
    _clampScheduled = true;
    scheduleMicrotask(() {
      _clampScheduled = false;
      clampOvershootNow();
    });
  }

  /// Jumps immediately to the bottom when pinned and not selecting text.
  void jumpToBottomNow() {
    if (_disposed ||
        !_isMountedCallback() ||
        !controller.hasClients ||
        !pinnedToBottom ||
        _selectionPausesAutoScrollCallback()) {
      return;
    }
    final max = controller.position.maxScrollExtent;
    if ((max - controller.offset).abs() < 1) return;
    _programmaticScrollCount++;
    try {
      controller.jumpTo(max);
    } finally {
      _programmaticScrollCount = math.max(0, _programmaticScrollCount - 1);
    }
  }

  /// Schedules a post-frame jump to the bottom.
  void scheduleJumpToBottom() {
    if (_scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      jumpToBottomNow();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Schedules a post-frame scroll to the bottom (smooth or immediate).
  void scheduleScrollToBottom({
    required bool smooth,
    required Duration Function() resolveSmoothDuration,
  }) {
    if (_disposed || _scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      scrollToBottom(
        smooth: smooth,
        resolveSmoothDuration: resolveSmoothDuration,
      );
    });
  }

  /// Scrolls to the bottom smoothly (for discrete jumps) or immediately (for
  /// high-frequency streaming chunks).
  ///
  /// [resolveSmoothDuration] is invoked lazily only after confirming the scroll
  /// view is mounted, attached, pinned, not paused by text selection, and needs
  /// a smooth animation (`smooth && delta > 36`).
  void scrollToBottom({
    required bool smooth,
    required Duration Function() resolveSmoothDuration,
  }) {
    if (_disposed ||
        !_isMountedCallback() ||
        !controller.hasClients ||
        !pinnedToBottom ||
        _selectionPausesAutoScrollCallback()) {
      return;
    }
    final max = controller.position.maxScrollExtent;
    final delta = (max - controller.offset).abs();
    if (delta < 1) return;
    if (smooth && delta > 36) {
      trackProgrammaticFuture(
        controller.animateTo(
          max,
          duration: resolveSmoothDuration(),
          curve: PolyglotMotion.easeOut,
        ),
      );
    } else {
      jumpToBottomNow();
    }
  }

  /// Tracks an async programmatic scroll operation so its synthetic
  /// [ScrollUpdateNotification]s do not override [pinnedToBottom].
  void trackProgrammaticFuture(Future<void> future) {
    _programmaticScrollCount++;
    unawaited(
      future.whenComplete(() {
        _programmaticScrollCount = math.max(0, _programmaticScrollCount - 1);
      }),
    );
  }

  /// Immediately jumps to [offset] while suppressing programmatic scroll side effects.
  void jumpToProgrammatic(double offset) {
    if (_disposed || !_isMountedCallback() || !controller.hasClients) return;
    _programmaticScrollCount++;
    try {
      controller.jumpTo(offset);
    } finally {
      _programmaticScrollCount = math.max(0, _programmaticScrollCount - 1);
    }
  }

  /// Marks the coordinator disposed so pending post-frame/microtask callbacks
  /// no-op safely, and releases the underlying [ScrollController].
  void dispose() {
    _disposed = true;
    controller.dispose();
  }
}
