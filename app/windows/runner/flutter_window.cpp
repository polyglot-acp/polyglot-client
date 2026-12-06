#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <cstdint>
#include <optional>

#include "flutter/generated_plugin_registrant.h"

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
  RegisterPlugins(flutter_controller_->engine());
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
}

void FlutterWindow::OnDestroy() {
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
