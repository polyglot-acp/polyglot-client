import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:nativeapi/nativeapi.dart' as native;

import 'desktop_window.dart';

/// Fail-open OS file/folder drag-and-drop bridge over `nativeapi.DropTarget`
/// attached to the active desktop window.
final class WindowDropBridge {
  WindowDropBridge();

  final ValueNotifier<bool> isDraggingOver = ValueNotifier<bool>(false);
  final StreamController<List<String>> _droppedPathsController =
      StreamController<List<String>>.broadcast();

  native.DropTarget? _dropTarget;
  native.ListenerId? _listenerId;
  bool _disposed = false;

  /// Emits normalized local file/folder paths whenever files are dropped onto
  /// the Polyglot window from Explorer or Finder.
  Stream<List<String>> get droppedPaths => _droppedPathsController.stream;

  /// Attaches the native OS drop target if supported on the current host.
  void attach() {
    if (_disposed || _dropTarget != null || !DesktopWindow.isSupported) return;
    try {
      if (!native.DropTarget.isSupported()) return;
      final window = DesktopWindow.current;
      if (window == null) return;
      final target = native.DropTarget.create(window);
      if (target == null) return;
      _dropTarget = target;
      _listenerId = target.addListener(_onDropEvent);
    } catch (error) {
      debugPrint('WindowDropBridge.attach skipped: $error');
    }
  }

  void _onDropEvent(native.DropTargetEvent event) {
    if (_disposed) return;
    switch (event) {
      case native.DropTargetEnteredEvent():
      case native.DropTargetMovedEvent():
        if (!isDraggingOver.value) {
          isDraggingOver.value = true;
        }
      case native.DropTargetExitedEvent():
        if (isDraggingOver.value) {
          isDraggingOver.value = false;
        }
      case native.DropTargetDroppedEvent(:final filePaths):
        if (isDraggingOver.value) {
          isDraggingOver.value = false;
        }
        final cleaned = filePaths
            .map((path) => path.trim())
            .where((path) => path.isNotEmpty)
            .toList(growable: false);
        if (cleaned.isNotEmpty && !_droppedPathsController.isClosed) {
          _droppedPathsController.add(cleaned);
        }
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final target = _dropTarget;
    final listenerId = _listenerId;
    _dropTarget = null;
    _listenerId = null;
    if (target != null) {
      try {
        if (listenerId != null) {
          target.removeListener(listenerId);
        }
        target.dispose();
      } catch (_) {
        // Ignore teardown errors on app exit.
      }
    }
    isDraggingOver.dispose();
    unawaited(_droppedPathsController.close());
  }
}
