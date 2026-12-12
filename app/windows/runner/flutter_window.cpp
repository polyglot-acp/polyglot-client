#include "flutter_window.h"

#include <desktop_webview_window/desktop_webview_window_plugin.h>
#include <file_selector_windows/file_selector_windows.h>
#include <flutter/standard_method_codec.h>
#include <webview_cef/webview_cef_plugin_c_api.h>

#include <cstdint>
#include <optional>

namespace {

void BringHwndToForeground(HWND hwnd) {
  if (!hwnd || !IsWindow(hwnd)) return;
  if (IsIconic(hwnd)) {
    ShowWindow(hwnd, SW_RESTORE);
  } else if (!IsWindowVisible(hwnd)) {
    ShowWindow(hwnd, SW_SHOW);
  }
  if (SetForegroundWindow(hwnd) && GetForegroundWindow() == hwnd) {
    return;
  }
  HWND foreground = GetForegroundWindow();
  const DWORD fg_thread =
      foreground ? GetWindowThreadProcessId(foreground, nullptr) : 0;
  const DWORD self_thread = GetCurrentThreadId();
  const bool attached = fg_thread != 0 && fg_thread != self_thread &&
                        AttachThreadInput(self_thread, fg_thread, TRUE) != 0;
  BringWindowToTop(hwnd);
  SetForegroundWindow(hwnd);
  if (attached) {
    AttachThreadInput(self_thread, fg_thread, FALSE);
  }
}

constexpr COLORREF kCuOverlayTransparentKey = RGB(1, 0, 1);
constexpr wchar_t kCuOverlayWindowClass[] = L"PolyglotCuBorderOverlay";

LRESULT CALLBACK CuOverlayWndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  switch (msg) {
    case WM_NCHITTEST:
      return HTTRANSPARENT;
    case WM_ERASEBKGND:
      return 1;
    case WM_PAINT: {
      PAINTSTRUCT ps;
      HDC hdc = BeginPaint(hwnd, &ps);
      RECT rc;
      GetClientRect(hwnd, &rc);
      HBRUSH key_brush = CreateSolidBrush(kCuOverlayTransparentKey);
      FillRect(hdc, &rc, key_brush);
      DeleteObject(key_brush);

      COLORREF border_color =
          static_cast<COLORREF>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
      if (border_color == 0) {
        border_color = RGB(240, 100, 40);
      }
      HBRUSH border_brush = CreateSolidBrush(border_color);
      const int t = 4;
      RECT top = {rc.left, rc.top, rc.right, rc.top + t};
      RECT bottom = {rc.left, rc.bottom - t, rc.right, rc.bottom};
      RECT left = {rc.left, rc.top, rc.left + t, rc.bottom};
      RECT right = {rc.right - t, rc.top, rc.right, rc.bottom};
      FillRect(hdc, &top, border_brush);
      FillRect(hdc, &bottom, border_brush);
      FillRect(hdc, &left, border_brush);
      FillRect(hdc, &right, border_brush);
      DeleteObject(border_brush);
      EndPaint(hwnd, &ps);
      return 0;
    }
    default:
      return DefWindowProcW(hwnd, msg, wp, lp);
  }
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  // Register lightweight native plugins eagerly; defer `webview_cef` until
  // `polyglot/cef_host -> ensureRegistered` is called so `libcef.dll` (~260 MB)
  // and its DXGI VSync thread stay completely unloaded when the built-in
  // browser is unused.
  auto* registry = flutter_controller_->engine();
  DesktopWebviewWindowPluginRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("DesktopWebviewWindowPlugin"));
  FileSelectorWindowsRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("FileSelectorWindows"));
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  RegisterHostChannel();

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::RegisterHostChannel() {
  if (!flutter_controller_ || !flutter_controller_->engine()) return;
  quick_prompt_host_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "polyglot/quick_prompt_host",
          &flutter::StandardMethodCodec::GetInstance());
  quick_prompt_host_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto& method = call.method_name();
        if (method == "isSupported") {
          // Windows uses an isolated child process (`--quick-prompt-panel`)
          // instead of a second in-process FlutterDesktopEngine to avoid
          // Impeller OpenGL ES dual-engine conflicts in flutter_windows.dll.
          result->Success(flutter::EncodableValue(false));
          return;
        }
        if (method == "getMainWindowHandle") {
          const int64_t handle = reinterpret_cast<int64_t>(GetHandle());
          result->Success(flutter::EncodableValue(handle));
          return;
        }
        if (method == "focusMainWindow") {
          BringHwndToForeground(GetHandle());
          result->Success();
          return;
        }
        result->NotImplemented();
      });

  cu_overlay_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "polyglot/cu_overlay",
          &flutter::StandardMethodCodec::GetInstance());
  cu_overlay_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto& method = call.method_name();
        if (method == "isSupported") {
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (method == "show") {
          uint32_t argb = 0xFFF06428;
          if (const auto* args =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = args->find(flutter::EncodableValue("colorArgb"));
            if (it != args->end()) {
              if (const auto* v32 = std::get_if<int32_t>(&it->second)) {
                argb = static_cast<uint32_t>(*v32);
              } else if (const auto* v64 = std::get_if<int64_t>(&it->second)) {
                argb = static_cast<uint32_t>(*v64);
              }
            }
          }
          ShowCuOverlay(argb);
          result->Success(flutter::EncodableValue(true));
          return;
        }
        if (method == "hide") {
          HideCuOverlay();
          result->Success(flutter::EncodableValue(true));
          return;
        }
        result->NotImplemented();
      });

  cef_host_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "polyglot/cef_host",
          &flutter::StandardMethodCodec::GetInstance());
  cef_host_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "ensureRegistered") {
          result->Success(flutter::EncodableValue(EnsureCefPluginRegistered()));
          return;
        }
        result->NotImplemented();
      });
}

bool FlutterWindow::EnsureCefPluginRegistered() {
  if (cef_plugin_registered_) {
    return true;
  }
  if (!flutter_controller_ || !flutter_controller_->engine()) {
    return false;
  }
  initCEFProcesses(::GetModuleHandleW(nullptr));
  WebviewCefPluginCApiRegisterWithRegistrar(
      flutter_controller_->engine()->GetRegistrarForPlugin(
          "WebviewCefPluginCApi"));
  cef_plugin_registered_ = true;
  return true;
}

void FlutterWindow::ShowCuOverlay(uint32_t argb) {
  static bool class_registered = false;
  HINSTANCE hinst = GetModuleHandleW(nullptr);
  if (!class_registered) {
    WNDCLASSEXW wc = {};
    wc.cbSize = sizeof(WNDCLASSEXW);
    wc.lpfnWndProc = CuOverlayWndProc;
    wc.hInstance = hinst;
    wc.lpszClassName = kCuOverlayWindowClass;
    if (RegisterClassExW(&wc) || GetLastError() == ERROR_CLASS_ALREADY_EXISTS) {
      class_registered = true;
    }
  }

  HMONITOR mon = MonitorFromWindow(GetHandle(), MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO mi = {};
  mi.cbSize = sizeof(MONITORINFO);
  RECT bounds = {0, 0, GetSystemMetrics(SM_CXSCREEN),
                 GetSystemMetrics(SM_CYSCREEN)};
  if (GetMonitorInfoW(mon, &mi)) {
    bounds = mi.rcMonitor;
  }

  if (!cu_overlay_hwnd_ || !IsWindow(cu_overlay_hwnd_)) {
    cu_overlay_hwnd_ = CreateWindowExW(
        WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOPMOST | WS_EX_TOOLWINDOW |
            WS_EX_NOACTIVATE,
        kCuOverlayWindowClass, L"", WS_POPUP, bounds.left, bounds.top,
        bounds.right - bounds.left, bounds.bottom - bounds.top, nullptr,
        nullptr, hinst, nullptr);
    if (!cu_overlay_hwnd_) return;
    SetLayeredWindowAttributes(cu_overlay_hwnd_, kCuOverlayTransparentKey, 224,
                               LWA_COLORKEY | LWA_ALPHA);
  }

  const COLORREF color =
      RGB((argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF);
  SetWindowLongPtrW(cu_overlay_hwnd_, GWLP_USERDATA,
                    static_cast<LONG_PTR>(color));
  SetWindowPos(cu_overlay_hwnd_, HWND_TOPMOST, bounds.left, bounds.top,
               bounds.right - bounds.left, bounds.bottom - bounds.top,
               SWP_NOACTIVATE | SWP_SHOWWINDOW);
  InvalidateRect(cu_overlay_hwnd_, nullptr, TRUE);
}

void FlutterWindow::HideCuOverlay() {
  if (cu_overlay_hwnd_ && IsWindow(cu_overlay_hwnd_)) {
    ShowWindow(cu_overlay_hwnd_, SW_HIDE);
  }
}

void FlutterWindow::DestroyCuOverlay() {
  if (cu_overlay_hwnd_ && IsWindow(cu_overlay_hwnd_)) {
    DestroyWindow(cu_overlay_hwnd_);
  }
  cu_overlay_hwnd_ = nullptr;
}

void FlutterWindow::OnDestroy() {
  DestroyCuOverlay();
  if (cef_host_channel_) {
    cef_host_channel_->SetMethodCallHandler(nullptr);
    cef_host_channel_.reset();
  }
  if (cu_overlay_channel_) {
    cu_overlay_channel_->SetMethodCallHandler(nullptr);
    cu_overlay_channel_.reset();
  }
  if (quick_prompt_host_channel_) {
    quick_prompt_host_channel_->SetMethodCallHandler(nullptr);
    quick_prompt_host_channel_.reset();
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
