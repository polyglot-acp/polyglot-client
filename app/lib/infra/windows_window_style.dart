import 'dart:ffi' as ffi;
import 'dart:io';

/// Win32 `user32.dll` window-style helper for the floating Godot Desktop Pet
/// overlay on Windows.
///
/// Addresses two Godot `DisplayServerWindows` limitations without bundling an
/// extra native DLL:
/// 1. **Taskbar & `Alt+Tab` hiding**: Godot creates its main window with
///    `WS_EX_APPWINDOW`, adding a taskbar button and `Alt+Tab` entry. Clearing
///    `WS_EX_APPWINDOW` and setting `WS_EX_TOOLWINDOW` (paired with a brief
///    `SW_HIDE` / `SW_SHOWNA` cycle when the style changes) instructs Windows
///    Explorer to drop the taskbar button while keeping the window topmost.
/// 2. **Cross-process mouse click-through**: Godot's
///    `DisplayServer.WINDOW_FLAG_MOUSE_PASSTHROUGH` only returns `HTTRANSPARENT`
///    from `WM_NCHITTEST`, which Win32 restricts to same-thread sibling windows
///    and never passes clicks through to other apps or the desktop. Toggling
///    `WS_EX_TRANSPARENT` alongside `WS_EX_LAYERED` enables true OS-level
///    cross-process click-through without clipping rendering via `SetWindowRgn`.
abstract final class WindowsWindowStyle {
  static const int gwlExStyle = -20;

  static const int wsExTransparent = 0x00000020;
  static const int wsExToolWindow = 0x00000080;
  static const int wsExAppWindow = 0x00040000;
  static const int wsExLayered = 0x00080000;
  static const int wsExNoRedirectionBitmap = 0x00200000;

  static const int lwaAlpha = 0x00000002;

  static const int swHide = 0;
  static const int swShowNa = 8;

  static const int swpNoSize = 0x0001;
  static const int swpNoMove = 0x0002;
  static const int swpNoZOrder = 0x0004;
  static const int swpNoActivate = 0x0010;
  static const int swpFrameChanged = 0x0020;
  static const int swpStyleSyncFlags =
      swpNoSize | swpNoMove | swpNoZOrder | swpNoActivate | swpFrameChanged;

  /// Computes the updated `GWL_EXSTYLE` bitmask that removes a top-level window
  /// from the Windows taskbar and `Alt+Tab` switcher while preserving all other
  /// flags (such as `WS_EX_TOPMOST`, `WS_EX_NOREDIRECTIONBITMAP`,
  /// `WS_EX_ACCEPTFILES`, `WS_EX_LAYERED`, and `WS_EX_TRANSPARENT`).
  static int computeToolWindowExStyle(int currentExStyle) =>
      (currentExStyle & ~wsExAppWindow) | wsExToolWindow;

  /// Computes the updated `GWL_EXSTYLE` bitmask for OS-level cross-process
  /// mouse click-through on Windows.
  ///
  /// When [enabled] is `true`, sets `WS_EX_LAYERED | WS_EX_TRANSPARENT`.
  /// When [enabled] is `false`, clears `WS_EX_TRANSPARENT` while keeping
  /// `WS_EX_LAYERED` intact so DWM never flips composition modes during hover
  /// enter/leave transitions.
  static int computeMousePassthroughExStyle(
    int currentExStyle, {
    required bool enabled,
  }) {
    if (enabled) {
      return currentExStyle | wsExLayered | wsExTransparent;
    }
    return currentExStyle & ~wsExTransparent;
  }

  /// Hides [hwnd] from the Windows taskbar and `Alt+Tab` switcher.
  ///
  /// Strictly idempotent: returns `true` without toggling visibility if
  /// `WS_EX_TOOLWINDOW` is already set and `WS_EX_APPWINDOW` is already clear.
  static bool hideFromTaskbar(int hwnd) {
    if (!Platform.isWindows || hwnd <= 0) return false;
    final bridge = _User32WindowStyleBridge.instance;
    if (bridge == null) return false;
    return bridge.hideFromTaskbar(hwnd);
  }

  /// Enables or disables OS-level cross-process mouse click-through on [hwnd].
  ///
  /// Strictly idempotent: avoids redundant Win32 calls when the extended style
  /// bits already match [enabled].
  static bool setMousePassthrough(int hwnd, {required bool enabled}) {
    if (!Platform.isWindows || hwnd <= 0) return false;
    final bridge = _User32WindowStyleBridge.instance;
    if (bridge == null) return false;
    return bridge.setMousePassthrough(hwnd, enabled: enabled);
  }
}

final class _User32WindowStyleBridge {
  _User32WindowStyleBridge._(ffi.DynamicLibrary user32)
    : _isWindow = user32
          .lookupFunction<
            ffi.Int32 Function(ffi.Pointer<ffi.Void>),
            int Function(ffi.Pointer<ffi.Void>)
          >('IsWindow'),
      _isWindowVisible = user32
          .lookupFunction<
            ffi.Int32 Function(ffi.Pointer<ffi.Void>),
            int Function(ffi.Pointer<ffi.Void>)
          >('IsWindowVisible'),
      _getWindowLongPtr = _lookupGetWindowLongPtr(user32),
      _setWindowLongPtr = _lookupSetWindowLongPtr(user32),
      _showWindow = user32
          .lookupFunction<
            ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Int32),
            int Function(ffi.Pointer<ffi.Void>, int)
          >('ShowWindow'),
      _setWindowPos = user32
          .lookupFunction<
            ffi.Int32 Function(
              ffi.Pointer<ffi.Void>,
              ffi.Pointer<ffi.Void>,
              ffi.Int32,
              ffi.Int32,
              ffi.Int32,
              ffi.Int32,
              ffi.Uint32,
            ),
            int Function(
              ffi.Pointer<ffi.Void>,
              ffi.Pointer<ffi.Void>,
              int,
              int,
              int,
              int,
              int,
            )
          >('SetWindowPos'),
      _setLayeredWindowAttributes = user32
          .lookupFunction<
            ffi.Int32 Function(
              ffi.Pointer<ffi.Void>,
              ffi.Uint32,
              ffi.Uint8,
              ffi.Uint32,
            ),
            int Function(ffi.Pointer<ffi.Void>, int, int, int)
          >('SetLayeredWindowAttributes');

  static _User32WindowStyleBridge? _instance;
  static bool _initAttempted = false;

  static _User32WindowStyleBridge? get instance {
    if (!Platform.isWindows) return null;
    if (_initAttempted) return _instance;
    _initAttempted = true;
    try {
      _instance = _User32WindowStyleBridge._(
        ffi.DynamicLibrary.open('user32.dll'),
      );
    } catch (_) {
      _instance = null;
    }
    return _instance;
  }

  static int Function(ffi.Pointer<ffi.Void>, int) _lookupGetWindowLongPtr(
    ffi.DynamicLibrary user32,
  ) {
    if (ffi.sizeOf<ffi.IntPtr>() == 8) {
      return user32.lookupFunction<
        ffi.IntPtr Function(ffi.Pointer<ffi.Void>, ffi.Int32),
        int Function(ffi.Pointer<ffi.Void>, int)
      >('GetWindowLongPtrW');
    }
    return user32.lookupFunction<
      ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Int32),
      int Function(ffi.Pointer<ffi.Void>, int)
    >('GetWindowLongW');
  }

  static int Function(ffi.Pointer<ffi.Void>, int, int) _lookupSetWindowLongPtr(
    ffi.DynamicLibrary user32,
  ) {
    if (ffi.sizeOf<ffi.IntPtr>() == 8) {
      return user32.lookupFunction<
        ffi.IntPtr Function(ffi.Pointer<ffi.Void>, ffi.Int32, ffi.IntPtr),
        int Function(ffi.Pointer<ffi.Void>, int, int)
      >('SetWindowLongPtrW');
    }
    return user32.lookupFunction<
      ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Int32, ffi.Int32),
      int Function(ffi.Pointer<ffi.Void>, int, int)
    >('SetWindowLongW');
  }

  final int Function(ffi.Pointer<ffi.Void>) _isWindow;
  final int Function(ffi.Pointer<ffi.Void>) _isWindowVisible;
  final int Function(ffi.Pointer<ffi.Void>, int) _getWindowLongPtr;
  final int Function(ffi.Pointer<ffi.Void>, int, int) _setWindowLongPtr;
  final int Function(ffi.Pointer<ffi.Void>, int) _showWindow;
  final int Function(
    ffi.Pointer<ffi.Void>,
    ffi.Pointer<ffi.Void>,
    int,
    int,
    int,
    int,
    int,
  )
  _setWindowPos;
  final int Function(ffi.Pointer<ffi.Void>, int, int, int)
  _setLayeredWindowAttributes;

  bool hideFromTaskbar(int hwnd) {
    final ptr = ffi.Pointer<ffi.Void>.fromAddress(hwnd);
    if (_isWindow(ptr) == 0) return false;
    final current = _getWindowLongPtr(ptr, WindowsWindowStyle.gwlExStyle);
    final next = WindowsWindowStyle.computeToolWindowExStyle(current);
    if (next == current) return true;

    // Windows Explorer only drops an existing taskbar button when the window
    // transitions through SW_HIDE before applying WS_EX_TOOLWINDOW.
    final wasVisible = _isWindowVisible(ptr) != 0;
    if (wasVisible) {
      _showWindow(ptr, WindowsWindowStyle.swHide);
    }
    _setWindowLongPtr(ptr, WindowsWindowStyle.gwlExStyle, next);
    _setWindowPos(
      ptr,
      ffi.nullptr,
      0,
      0,
      0,
      0,
      WindowsWindowStyle.swpStyleSyncFlags,
    );
    if (wasVisible) {
      _showWindow(ptr, WindowsWindowStyle.swShowNa);
    }
    return true;
  }

  bool setMousePassthrough(int hwnd, {required bool enabled}) {
    final ptr = ffi.Pointer<ffi.Void>.fromAddress(hwnd);
    if (_isWindow(ptr) == 0) return false;
    final current = _getWindowLongPtr(ptr, WindowsWindowStyle.gwlExStyle);
    final next = WindowsWindowStyle.computeMousePassthroughExStyle(
      current,
      enabled: enabled,
    );
    if (next == current) return true;

    final addingLayered =
        (current & WindowsWindowStyle.wsExLayered) == 0 &&
        (next & WindowsWindowStyle.wsExLayered) != 0;
    _setWindowLongPtr(ptr, WindowsWindowStyle.gwlExStyle, next);
    if (addingLayered) {
      // Ensure layered opacity starts at 100% (255) rather than Win32's
      // uninitialized 0 alpha so DirectComposition and non-DirectComposition
      // renderers (Vulkan / OpenGL) both stay visible with per-pixel alpha.
      _setLayeredWindowAttributes(ptr, 0, 255, WindowsWindowStyle.lwaAlpha);
    }
    return true;
  }
}
