import 'package:flutter/foundation.dart';
import 'package:nativeapi/nativeapi.dart' as native;

import 'desktop_window.dart';

/// Registration state of the global Quick-Prompt OS hotkey.
enum QuickPromptHotkeyState { active, disabled, unsupported, conflict }

/// Injectable backend seam over `nativeapi.ShortcutManager` so hotkey lifecycle
/// and conflict transitions can be contract-tested without touching the host OS.
abstract interface class GlobalHotkeyBackend {
  bool get isSupported;
  bool isValidAccelerator(String accelerator);
  int? registerGlobal(String accelerator, {required String description});
  bool unregisterById(int shortcutId);
  int? addActivatedListener(void Function(int shortcutId) onActivated);
  void removeListener(int listenerId);
}

final class _NativeGlobalHotkeyBackend implements GlobalHotkeyBackend {
  const _NativeGlobalHotkeyBackend();

  @override
  bool get isSupported {
    if (!DesktopWindow.isSupported) return false;
    try {
      return native.ShortcutManager.instance.isSupported();
    } catch (_) {
      return false;
    }
  }

  @override
  bool isValidAccelerator(String accelerator) {
    try {
      return native.ShortcutManager.instance.isValidAccelerator(accelerator);
    } catch (_) {
      return false;
    }
  }

  @override
  int? registerGlobal(String accelerator, {required String description}) {
    try {
      // IMPORTANT: pass `callback: null` and listen via `addListener` instead
      // of `registerWithAcceleratorAndCallback`. On Windows, `WM_HOTKEY` fires
      // on a dedicated background hotkey thread, so `NativeCallable.listener`
      // inside `addListener` is required for isolate-safe delivery.
      final shortcut = native.ShortcutManager.instance.registerWithOptions(
        native.ShortcutOptions(
          accelerator: accelerator,
          description: description,
          scope: native.ShortcutScope.global,
          enabled: true,
        ),
      );
      if (shortcut == null) return null;
      return shortcut.id;
    } catch (error) {
      debugPrint('GlobalHotkeyBackend.registerGlobal failed ($accelerator): $error');
      return null;
    }
  }

  @override
  bool unregisterById(int shortcutId) {
    try {
      return native.ShortcutManager.instance.unregisterWithId(shortcutId);
    } catch (_) {
      return false;
    }
  }

  @override
  int? addActivatedListener(void Function(int shortcutId) onActivated) {
    try {
      return native.ShortcutManager.instance.addListener((event) {
        if (event is native.ShortcutActivatedEvent) {
          onActivated(event.shortcutId);
        }
      });
    } catch (error) {
      debugPrint('GlobalHotkeyBackend.addActivatedListener failed: $error');
      return null;
    }
  }

  @override
  void removeListener(int listenerId) {
    try {
      native.ShortcutManager.instance.removeListener(listenerId);
    } catch (_) {
      // Ignore cleanup errors on exit.
    }
  }
}

/// Manages global OS hotkey registration for the M4-G Quick-Prompt floating
/// window across Windows and macOS, exposing live registration health for
/// `Settings → Shortcuts`.
final class QuickPromptHotkeyController {
  QuickPromptHotkeyController({
    required this.onTriggered,
    GlobalHotkeyBackend? backend,
  }) : _backend = backend ?? const _NativeGlobalHotkeyBackend();

  final VoidCallback onTriggered;
  final GlobalHotkeyBackend _backend;

  final ValueNotifier<QuickPromptHotkeyState> status =
      ValueNotifier<QuickPromptHotkeyState>(QuickPromptHotkeyState.disabled);

  int? _listenerId;
  int? _registeredShortcutId;
  String? _registeredAccelerator;
  bool _disposed = false;

  String? get activeAccelerator => _registeredAccelerator;

  /// Reconciles live OS hotkey registration with [enabled] and [accelerator].
  void sync({required bool enabled, required String accelerator}) {
    if (_disposed) return;

    if (!enabled) {
      _unregisterActive();
      status.value = QuickPromptHotkeyState.disabled;
      return;
    }

    if (!_backend.isSupported) {
      _unregisterActive();
      status.value = QuickPromptHotkeyState.unsupported;
      return;
    }

    final normalized = accelerator.trim();
    if (_registeredShortcutId != null && _registeredAccelerator == normalized) {
      status.value = QuickPromptHotkeyState.active;
      return;
    }

    _unregisterActive();

    if (normalized.isEmpty || !_backend.isValidAccelerator(normalized)) {
      status.value = QuickPromptHotkeyState.conflict;
      return;
    }

    _ensureListenerAttached();
    final id = _backend.registerGlobal(
      normalized,
      description: 'Polyglot Quick-Prompt',
    );
    if (id == null) {
      status.value = QuickPromptHotkeyState.conflict;
      return;
    }

    _registeredShortcutId = id;
    _registeredAccelerator = normalized;
    status.value = QuickPromptHotkeyState.active;
  }

  void _ensureListenerAttached() {
    if (_listenerId != null) return;
    _listenerId = _backend.addActivatedListener((shortcutId) {
      if (_disposed) return;
      if (_registeredShortcutId != null && shortcutId == _registeredShortcutId) {
        onTriggered();
      }
    });
  }

  void _unregisterActive() {
    final id = _registeredShortcutId;
    _registeredShortcutId = null;
    _registeredAccelerator = null;
    if (id != null) {
      _backend.unregisterById(id);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _unregisterActive();
    final listenerId = _listenerId;
    _listenerId = null;
    if (listenerId != null) {
      _backend.removeListener(listenerId);
    }
    status.dispose();
  }
}
