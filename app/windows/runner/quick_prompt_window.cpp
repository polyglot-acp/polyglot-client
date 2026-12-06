#include "quick_prompt_window.h"

#include <dwmapi.h>
#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <shellapi.h>

#include <algorithm>
#include <cmath>
#include <vector>

namespace {

constexpr const wchar_t kQuickPromptClassName[] =
    L"POLYGLOT_QUICK_PROMPT_WINDOW";

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

#ifndef DWMWA_WINDOW_CORNER_PREFERENCE
#define DWMWA_WINDOW_CORNER_PREFERENCE 33
#endif

#ifndef DWMWA_SYSTEMBACKDROP_TYPE
#define DWMWA_SYSTEMBACKDROP_TYPE 38
#endif

constexpr DWORD kDwmCornerRound = 2;             // DWMWCP_ROUND
constexpr DWORD kDwmBackdropTransientWindow = 3; // DWMSBT_TRANSIENTWINDOW

bool g_quick_prompt_class_registered = false;

void EnsureQuickPromptWindowClass(WNDPROC wnd_proc) {
  if (g_quick_prompt_class_registered) {
    return;
  }
  WNDCLASSEXW wc{};
  wc.cbSize = sizeof(WNDCLASSEXW);
  wc.style = CS_HREDRAW | CS_VREDRAW;
  wc.lpfnWndProc = wnd_proc;
  wc.hInstance = GetModuleHandleW(nullptr);
  wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  wc.hbrBackground = nullptr;
  wc.lpszClassName = kQuickPromptClassName;
  if (RegisterClassExW(&wc) != 0) {
    g_quick_prompt_class_registered = true;
  }
}

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return {};
  const int size_needed = WideCharToMultiByte(
      CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), nullptr, 0,
      nullptr, nullptr);
  if (size_needed <= 0) return {};
  std::string utf8(static_cast<size_t>(size_needed), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                      utf8.data(), size_needed, nullptr, nullptr);
  return utf8;
}

double GetScaleForMonitor(HMONITOR monitor) {
  const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  return dpi > 0 ? static_cast<double>(dpi) / 96.0 : 1.0;
}

double GetScaleForHwnd(HWND hwnd) {
  const UINT dpi = FlutterDesktopGetDpiForHWND(hwnd);
  return dpi > 0 ? static_cast<double>(dpi) / 96.0 : 1.0;
}

void ForceForegroundWindow(HWND hwnd) {
  if (!hwnd || !IsWindow(hwnd)) return;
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

int ReadIntArg(const flutter::EncodableMap& args,
               const char* key,
               int fallback) {
  const auto it = args.find(flutter::EncodableValue(key));
  if (it == args.end()) return fallback;
  if (const auto* d = std::get_if<double>(&it->second)) {
    return static_cast<int>(std::lround(*d));
  }
  if (const auto* i = std::get_if<int32_t>(&it->second)) {
    return *i;
  }
  if (const auto* i64 = std::get_if<int64_t>(&it->second)) {
    return static_cast<int>(*i64);
  }
  return fallback;
}

std::string ReadStringArg(const flutter::EncodableMap& args, const char* key) {
  const auto it = args.find(flutter::EncodableValue(key));
  if (it == args.end()) return {};
  if (const auto* s = std::get_if<std::string>(&it->second)) {
    return *s;
  }
  return {};
}

}  // namespace

QuickPromptWindow::QuickPromptWindow(HWND main_hwnd,
                                     flutter::BinaryMessenger* main_messenger)
    : main_hwnd_(main_hwnd), main_messenger_(main_messenger) {}

QuickPromptWindow::~QuickPromptWindow() {
  Destroy();
}

void QuickPromptWindow::RegisterMainChannel() {
  if (!main_messenger_ || main_channel_) return;
  main_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          main_messenger_, "polyglot/quick_prompt_host",
          &flutter::StandardMethodCodec::GetInstance());
  main_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HandleMainMethodCall(call, std::move(result));
      });
}

void QuickPromptWindow::Destroy() {
  if (main_channel_) {
    main_channel_->SetMethodCallHandler(nullptr);
    main_channel_.reset();
  }
  if (panel_channel_) {
    panel_channel_->SetMethodCallHandler(nullptr);
    panel_channel_.reset();
  }
  child_hwnd_ = nullptr;
  flutter_controller_.reset();
  if (hwnd_) {
    HWND to_destroy = hwnd_;
    hwnd_ = nullptr;
    SetWindowLongPtrW(to_destroy, GWLP_USERDATA, 0);
    DestroyWindow(to_destroy);
  }
  is_visible_ = false;
  panel_ready_ = false;
  pending_show_ = false;
}

bool QuickPromptWindow::EnsureCreated(int logical_width, int logical_height) {
  if (hwnd_ && flutter_controller_) {
    return true;
  }

  EnsureQuickPromptWindowClass(&QuickPromptWindow::WndProc);
  logical_width_ = std::clamp(logical_width, 520, 920);
  logical_height_ = std::clamp(logical_height, 164, 560);

  POINT cursor{};
  GetCursorPos(&cursor);
  HMONITOR monitor = MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST);
  const double scale = GetScaleForMonitor(monitor);
  const int phys_w = static_cast<int>(std::lround(logical_width_ * scale));
  const int phys_h = static_cast<int>(std::lround(logical_height_ * scale));

  hwnd_ = CreateWindowExW(
      WS_EX_TOPMOST | WS_EX_TOOLWINDOW, kQuickPromptClassName,
      L"Polyglot Quick-Prompt", WS_POPUP | WS_CLIPCHILDREN | WS_CLIPSIBLINGS,
      0, 0, phys_w, phys_h, nullptr, nullptr, GetModuleHandleW(nullptr), this);
  if (!hwnd_) {
    return false;
  }

  ApplyDwmStyling();
  DragAcceptFiles(hwnd_, TRUE);
  PositionOnCursorMonitor(logical_width_, logical_height_);

  flutter::DartProject project(L"data");
  project.set_dart_entrypoint("quickPromptMain");

  RECT client{};
  GetClientRect(hwnd_, &client);
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      client.right - client.left, client.bottom - client.top, project);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    Destroy();
    return false;
  }

  child_hwnd_ = flutter_controller_->view()->GetNativeWindow();
  SetParent(child_hwnd_, hwnd_);
  MoveWindow(child_hwnd_, client.left, client.top, client.right - client.left,
             client.bottom - client.top, TRUE);

  panel_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "polyglot/quick_prompt_panel",
          &flutter::StandardMethodCodec::GetInstance());
  panel_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HandlePanelMethodCall(call, std::move(result));
      });

  flutter_controller_->ForceRedraw();
  return true;
}

void QuickPromptWindow::ApplyDwmStyling() {
  if (!hwnd_) return;
  BOOL dark = TRUE;
  DwmSetWindowAttribute(hwnd_, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark,
                        sizeof(dark));
  DWORD corner_pref = kDwmCornerRound;
  DwmSetWindowAttribute(hwnd_, DWMWA_WINDOW_CORNER_PREFERENCE, &corner_pref,
                        sizeof(corner_pref));
  // Extend DWM composition into the full frameless client area for native
  // Windows 11 drop shadow + Acrylic/translucent backdrop behind Flutter.
  MARGINS margins = {-1, -1, -1, -1};
  DwmExtendFrameIntoClientArea(hwnd_, &margins);
  DWORD backdrop = kDwmBackdropTransientWindow;
  DwmSetWindowAttribute(hwnd_, DWMWA_SYSTEMBACKDROP_TYPE, &backdrop,
                        sizeof(backdrop));
}

void QuickPromptWindow::PositionOnCursorMonitor(int logical_width,
                                                int logical_height) {
  if (!hwnd_) return;
  POINT cursor{};
  GetCursorPos(&cursor);
  HMONITOR monitor = MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi{};
  mi.cbSize = sizeof(MONITORINFO);
  if (!GetMonitorInfoW(monitor, &mi)) {
    return;
  }

  const double scale = GetScaleForMonitor(monitor);
  const int phys_w = static_cast<int>(std::lround(logical_width * scale));
  const int phys_h = static_cast<int>(std::lround(logical_height * scale));
  const int work_w = mi.rcWork.right - mi.rcWork.left;
  const int work_h = mi.rcWork.bottom - mi.rcWork.top;

  // Anchor slightly above vertical center using the expanded height (470dp)
  // so compact -> expanded growth opens smoothly downward without shifting up.
  const int anchor_h = std::min(
      work_h,
      std::max(phys_h, static_cast<int>(std::lround(470.0 * scale))));
  const int x = mi.rcWork.left + std::max(0, (work_w - phys_w) / 2);
  const int max_y_offset = std::max(0, work_h - phys_h);
  const int desired_y_offset = static_cast<int>(
      std::lround((work_h - anchor_h) * 0.34));
  const int min_top_margin =
      std::min(max_y_offset, static_cast<int>(std::lround(24.0 * scale)));
  const int y = mi.rcWork.top +
                std::clamp(desired_y_offset, min_top_margin, max_y_offset);

  SetWindowPos(hwnd_, HWND_TOPMOST, x, y, phys_w, phys_h,
               SWP_NOACTIVATE | SWP_NOOWNERZORDER);
}

void QuickPromptWindow::ShowNow(int logical_width, int logical_height) {
  if (!hwnd_) return;
  pending_show_ = false;
  logical_width_ = std::clamp(logical_width, 520, 920);
  logical_height_ = std::clamp(logical_height, 164, 560);

  HWND fg = GetForegroundWindow();
  if (fg && fg != hwnd_) {
    previous_foreground_hwnd_ = fg;
  }

  PositionOnCursorMonitor(logical_width_, logical_height_);
  ShowWindow(hwnd_, SW_SHOW);
  ForceForegroundWindow(hwnd_);
  if (child_hwnd_) {
    SetFocus(child_hwnd_);
  }
  if (flutter_controller_) {
    flutter_controller_->ForceRedraw();
  }
  is_visible_ = true;

  if (panel_channel_ && panel_ready_) {
    panel_channel_->InvokeMethod("onShown",
                                 std::make_unique<flutter::EncodableValue>());
  }
}

void QuickPromptWindow::HideNow(bool restore_previous_focus) {
  pending_show_ = false;
  if (!hwnd_) return;
  const bool was_visible = is_visible_;
  is_visible_ = false;
  ShowWindow(hwnd_, SW_HIDE);
  if (restore_previous_focus && was_visible && previous_foreground_hwnd_ &&
      previous_foreground_hwnd_ != hwnd_ &&
      IsWindow(previous_foreground_hwnd_) &&
      IsWindowVisible(previous_foreground_hwnd_)) {
    SetForegroundWindow(previous_foreground_hwnd_);
  }
  if (was_visible && main_channel_) {
    main_channel_->InvokeMethod("onDismissed",
                                std::make_unique<flutter::EncodableValue>());
  }
}

void QuickPromptWindow::ResizeNow(int logical_width, int logical_height) {
  if (!hwnd_) return;
  const int clamped_w = std::clamp(logical_width, 520, 920);
  const int clamped_h = std::clamp(logical_height, 164, 560);
  logical_width_ = clamped_w;
  logical_height_ = clamped_h;

  const double scale = GetScaleForHwnd(hwnd_);
  const int phys_w = static_cast<int>(std::lround(clamped_w * scale));
  const int phys_h = static_cast<int>(std::lround(clamped_h * scale));

  RECT rect{};
  if (GetWindowRect(hwnd_, &rect)) {
    const int cur_w = rect.right - rect.left;
    const int cur_h = rect.bottom - rect.top;
    if (std::abs(cur_w - phys_w) < 4 && std::abs(cur_h - phys_h) < 4) {
      return;
    }
  }

  SetWindowPos(hwnd_, HWND_TOPMOST, 0, 0, phys_w, phys_h,
               SWP_NOMOVE | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
}

void QuickPromptWindow::FocusMainWindow() {
  HideNow(/*restore_previous_focus=*/false);
  if (!main_hwnd_ || !IsWindow(main_hwnd_)) return;
  if (IsIconic(main_hwnd_)) {
    ShowWindow(main_hwnd_, SW_RESTORE);
  } else if (!IsWindowVisible(main_hwnd_)) {
    ShowWindow(main_hwnd_, SW_SHOW);
  }
  ForceForegroundWindow(main_hwnd_);
}

void QuickPromptWindow::PushStateToPanel(const std::string& state_json) {
  latest_state_json_ = state_json;
  if (panel_channel_ && panel_ready_) {
    panel_channel_->InvokeMethod(
        "onState", std::make_unique<flutter::EncodableValue>(state_json));
  }
}

void QuickPromptWindow::HandleDroppedFiles(HDROP drop_handle) {
  if (!drop_handle) return;
  const UINT count = DragQueryFileW(drop_handle, 0xFFFFFFFF, nullptr, 0);
  flutter::EncodableList paths;
  paths.reserve(count);
  for (UINT i = 0; i < count; ++i) {
    const UINT len = DragQueryFileW(drop_handle, i, nullptr, 0);
    if (len == 0) continue;
    std::wstring buf(len, L'\0');
    if (DragQueryFileW(drop_handle, i, buf.data(), len + 1) > 0) {
      paths.emplace_back(WideToUtf8(buf));
    }
  }
  DragFinish(drop_handle);

  if (!paths.empty() && panel_channel_ && panel_ready_) {
    panel_channel_->InvokeMethod(
        "onDroppedFiles",
        std::make_unique<flutter::EncodableValue>(std::move(paths)));
  }
}

void QuickPromptWindow::HandleMainMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const auto& method = call.method_name();

  if (method == "isSupported") {
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "isVisible") {
    result->Success(flutter::EncodableValue(is_visible_));
    return;
  }

  if (method == "prewarm") {
    const bool ok = EnsureCreated(logical_width_, logical_height_);
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  if (method == "show") {
    int width = 660;
    int height = 250;
    std::string state_json;
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      width = ReadIntArg(*args, "width", 660);
      height = ReadIntArg(*args, "height", 250);
      state_json = ReadStringArg(*args, "stateJson");
    }
    if (!EnsureCreated(width, height)) {
      result->Success(flutter::EncodableValue(false));
      return;
    }
    if (!state_json.empty()) {
      PushStateToPanel(state_json);
    }
    logical_width_ = std::clamp(width, 520, 920);
    logical_height_ = std::clamp(height, 164, 560);
    if (panel_ready_) {
      PostMessageW(hwnd_, kMsgAsyncShow, static_cast<WPARAM>(logical_width_),
                   static_cast<LPARAM>(logical_height_));
    } else {
      pending_show_ = true;
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "hide") {
    if (hwnd_) {
      PostMessageW(hwnd_, kMsgAsyncHide, 1, 0);
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "pushState") {
    if (const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      const std::string state_json = ReadStringArg(*args, "stateJson");
      if (!state_json.empty()) {
        PushStateToPanel(state_json);
      }
    }
    result->Success();
    return;
  }

  if (method == "resize") {
    if (hwnd_) {
      int width = logical_width_;
      int height = logical_height_;
      if (const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments())) {
        width = ReadIntArg(*args, "width", logical_width_);
        height = ReadIntArg(*args, "height", logical_height_);
      }
      PostMessageW(hwnd_, kMsgAsyncResize, static_cast<WPARAM>(width),
                   static_cast<LPARAM>(height));
    }
    result->Success();
    return;
  }

  if (method == "focusMainWindow") {
    FocusMainWindow();
    result->Success();
    return;
  }

  result->NotImplemented();
}

void QuickPromptWindow::HandlePanelMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const auto& method = call.method_name();

  if (method == "ready") {
    panel_ready_ = true;
    if (!latest_state_json_.empty() && panel_channel_) {
      panel_channel_->InvokeMethod(
          "onState",
          std::make_unique<flutter::EncodableValue>(latest_state_json_));
    }
    if (pending_show_ && hwnd_) {
      PostMessageW(hwnd_, kMsgAsyncShow, static_cast<WPARAM>(logical_width_),
                   static_cast<LPARAM>(logical_height_));
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "resize") {
    if (hwnd_) {
      int width = logical_width_;
      int height = logical_height_;
      if (const auto* args =
              std::get_if<flutter::EncodableMap>(call.arguments())) {
        width = ReadIntArg(*args, "width", logical_width_);
        height = ReadIntArg(*args, "height", logical_height_);
      }
      // Always post asynchronously so SetWindowPos never re-enters Flutter's
      // SchedulerBinding.handleDrawFrame().
      PostMessageW(hwnd_, kMsgAsyncResize, static_cast<WPARAM>(width),
                   static_cast<LPARAM>(height));
    }
    result->Success();
    return;
  }

  if (method == "startDrag") {
    if (hwnd_) {
      PostMessageW(hwnd_, kMsgAsyncStartDrag, 0, 0);
    }
    result->Success();
    return;
  }

  if (method == "dismiss") {
    if (hwnd_) {
      PostMessageW(hwnd_, kMsgAsyncHide, 1, 0);
    }
    result->Success();
    return;
  }

  if (method == "expandToMain") {
    FocusMainWindow();
    if (main_channel_) {
      main_channel_->InvokeMethod(
          "onExpandToMain",
          call.arguments()
              ? std::make_unique<flutter::EncodableValue>(*call.arguments())
              : std::make_unique<flutter::EncodableValue>());
    }
    result->Success();
    return;
  }

  if (method == "submit") {
    if (main_channel_) {
      main_channel_->InvokeMethod(
          "onSubmit",
          call.arguments()
              ? std::make_unique<flutter::EncodableValue>(*call.arguments())
              : std::make_unique<flutter::EncodableValue>());
    }
    result->Success();
    return;
  }

  if (method == "selectTarget") {
    if (main_channel_) {
      main_channel_->InvokeMethod(
          "onSelectTarget",
          call.arguments()
              ? std::make_unique<flutter::EncodableValue>(*call.arguments())
              : std::make_unique<flutter::EncodableValue>());
    }
    result->Success();
    return;
  }

  if (method == "selectAgent") {
    if (main_channel_) {
      main_channel_->InvokeMethod(
          "onSelectAgent",
          call.arguments()
              ? std::make_unique<flutter::EncodableValue>(*call.arguments())
              : std::make_unique<flutter::EncodableValue>());
    }
    result->Success();
    return;
  }

  result->NotImplemented();
}

LRESULT CALLBACK QuickPromptWindow::WndProc(HWND hwnd,
                                            UINT message,
                                            WPARAM wparam,
                                            LPARAM lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto* cs = reinterpret_cast<CREATESTRUCTW*>(lparam);
    auto* self = static_cast<QuickPromptWindow*>(cs->lpCreateParams);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
  }
  auto* self = reinterpret_cast<QuickPromptWindow*>(
      GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (self) {
    return self->MessageHandler(hwnd, message, wparam, lparam);
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

LRESULT QuickPromptWindow::MessageHandler(HWND hwnd,
                                          UINT message,
                                          WPARAM wparam,
                                          LPARAM lparam) noexcept {
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case kMsgAsyncResize:
      ResizeNow(static_cast<int>(wparam), static_cast<int>(lparam));
      return 0;

    case kMsgAsyncShow:
      ShowNow(static_cast<int>(wparam), static_cast<int>(lparam));
      return 0;

    case kMsgAsyncHide:
      HideNow(wparam != 0);
      return 0;

    case kMsgAsyncStartDrag:
      ReleaseCapture();
      SendMessageW(hwnd, WM_NCLBUTTONDOWN, HTCAPTION, 0);
      return 0;

    case WM_ERASEBKGND:
      return 1;

    case WM_SIZE:
      if (child_hwnd_) {
        RECT rect{};
        GetClientRect(hwnd, &rect);
        MoveWindow(child_hwnd_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      return 0;

    case WM_DPICHANGED: {
      const auto* suggested = reinterpret_cast<const RECT*>(lparam);
      if (suggested) {
        SetWindowPos(hwnd, nullptr, suggested->left, suggested->top,
                     suggested->right - suggested->left,
                     suggested->bottom - suggested->top,
                     SWP_NOZORDER | SWP_NOACTIVATE);
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (LOWORD(wparam) != WA_INACTIVE && child_hwnd_) {
        SetFocus(child_hwnd_);
      }
      return 0;

    case WM_DROPFILES:
      HandleDroppedFiles(reinterpret_cast<HDROP>(wparam));
      return 0;

    case WM_CLOSE:
      // Never destroy on Alt+F4/close; hide so the next summon is instant.
      HideNow(/*restore_previous_focus=*/true);
      return 0;

    case WM_FONTCHANGE:
      if (flutter_controller_ && flutter_controller_->engine()) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      return 0;
  }

  return DefWindowProcW(hwnd, message, wparam, lparam);
}
