import 'dart:io';

import 'package:flutter/services.dart';

import 'quick_prompt_hotkey.dart';

/// Seam over the native click-through screen border overlay (`polyglot/cu_overlay`)
/// hosted in `app/windows/runner/flutter_window.cpp` and
/// `app/macos/Runner/MainFlutterWindow.swift`. Zero idle CPU when hidden.
abstract interface class ComputerUseOverlayBridge {
  Future<void> show({int colorArgb = 0xFFF06428});
  Future<void> hide();
}

/// Real MethodChannel implementation backed by native runner overlay windows.
final class MethodChannelComputerUseOverlayBridge
    implements ComputerUseOverlayBridge {
  const MethodChannelComputerUseOverlayBridge();

  static const MethodChannel _channel = MethodChannel('polyglot/cu_overlay');

  @override
  Future<void> show({int colorArgb = 0xFFF06428}) async {
    try {
      await _channel.invokeMethod<bool>('show', <String, Object?>{
        'colorArgb': colorArgb,
      });
    } catch (_) {
      // Fail-open in headless tests or unsupported platforms.
    }
  }

  @override
  Future<void> hide() async {
    try {
      await _channel.invokeMethod<bool>('hide');
    } catch (_) {
      // Ignore cleanup errors on shutdown/headless tests.
    }
  }
}

/// Active-only OS-global emergency kill-switch hotkey controller reusing
/// `nativeapi.ShortcutManager` via [GlobalHotkeyBackend].
///
/// Armed strictly while a Computer Use action is executing and disarmed
/// immediately afterward so idle CPU overhead is strictly 0% and no global
/// chord is held while Computer Use is idle.
final class ComputerUseKillSwitchHotkey {
  ComputerUseKillSwitchHotkey({
    required this.onEmergencyStop,
    GlobalHotkeyBackend? backend,
    bool? isMacOverride,
  }) : _backend = backend ?? const NativeGlobalHotkeyBackend(),
       _isMac = isMacOverride ?? Platform.isMacOS;

  final VoidCallback onEmergencyStop;
  final GlobalHotkeyBackend _backend;
  final bool _isMac;

  int? _listenerId;
  int? _shortcutId;
  String? _activeAccelerator;
  bool _disposed = false;

  bool get isArmed => _shortcutId != null;
  String? get activeAccelerator => _activeAccelerator;

  List<String> get candidateAccelerators => _isMac
      ? const <String>['Ctrl+Option+Shift+Escape', 'Ctrl+Option+Shift+X']
      : const <String>['Ctrl+Alt+Shift+Escape', 'Ctrl+Alt+Shift+X'];

  String get displayLabel =>
      _activeAccelerator ??
      (_isMac ? '⌃⌥⇧Esc' : 'Ctrl+Alt+Shift+Esc');

  /// Registers the global kill-switch hotkey while Computer Use is active.
  bool arm() {
    if (_disposed) return false;
    if (_shortcutId != null) return true;
    if (!_backend.isSupported) return false;

    _listenerId ??= _backend.addActivatedListener((id) {
      if (_disposed) return;
      if (_shortcutId != null && id == _shortcutId) {
        onEmergencyStop();
      }
    });

    for (final accel in candidateAccelerators) {
      if (!_backend.isValidAccelerator(accel)) continue;
      final id = _backend.registerGlobal(
        accel,
        description: 'Polyglot Computer Use Emergency Stop',
      );
      if (id != null) {
        _shortcutId = id;
        _activeAccelerator = accel;
        return true;
      }
    }
    return false;
  }

  /// Unregisters the global kill-switch hotkey immediately on idle/stop.
  void disarm() {
    final id = _shortcutId;
    _shortcutId = null;
    _activeAccelerator = null;
    if (id != null) {
      _backend.unregisterById(id);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    disarm();
    final listener = _listenerId;
    _listenerId = null;
    if (listener != null) {
      _backend.removeListener(listener);
    }
  }
}
