#ifndef RUNNER_QUICK_PROMPT_WINDOW_H_
#define RUNNER_QUICK_PROMPT_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>
#include <string>
#include <vector>

// Dedicated frameless, translucent, always-on-top Quick-Prompt window hosted
// inside an isolated child process (`polyglot.exe --quick-prompt-panel ...`).
//
// Running in its own OS process guarantees strictly one FlutterDesktopEngine /
// Impeller OpenGL ES context per Windows process (avoiding flutter_windows.dll
// dual-engine crashes) while keeping the main Polyglot workbench untouched.
class QuickPromptWindow {
 public:
  QuickPromptWindow(HWND parent_hwnd,
                    std::vector<std::string> dart_entrypoint_args);
  ~QuickPromptWindow();

  QuickPromptWindow(const QuickPromptWindow&) = delete;
  QuickPromptWindow& operator=(const QuickPromptWindow&) = delete;

  // Creates the hidden frameless window and boots the `quickPromptMain` engine.
  bool Create();

  // Tears down the engine and native window cleanly on child process exit.
  void Destroy();

 private:
  static constexpr UINT kMsgAsyncResize = WM_APP + 101;
  static constexpr UINT kMsgAsyncShow = WM_APP + 102;
  static constexpr UINT kMsgAsyncHide = WM_APP + 103;
  static constexpr UINT kMsgAsyncStartDrag = WM_APP + 104;
  static constexpr UINT_PTR kTimerParentWatchdog = 1;

  void ApplyDwmStyling();
  void PositionOnCursorMonitor(int logical_width, int logical_height);
  void ShowNow(int logical_width, int logical_height);
  void HideNow(bool restore_previous_focus, bool notify_dart);
  void ResizeNow(int logical_width, int logical_height);
  void FocusParentWindow();
  void HandleDroppedFiles(HDROP drop_handle);

  void HandleWindowMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  static LRESULT CALLBACK WndProc(HWND hwnd,
                                  UINT message,
                                  WPARAM wparam,
                                  LPARAM lparam) noexcept;
  LRESULT MessageHandler(HWND hwnd,
                         UINT message,
                         WPARAM wparam,
                         LPARAM lparam) noexcept;

  HWND parent_hwnd_ = nullptr;
  std::vector<std::string> dart_entrypoint_args_;

  HWND hwnd_ = nullptr;
  HWND child_hwnd_ = nullptr;
  HWND previous_foreground_hwnd_ = nullptr;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;

  bool is_visible_ = false;
  int logical_width_ = 640;
  int logical_height_ = 168;
  bool has_anchor_rect_ = false;
  RECT anchor_rect_{};
};

#endif  // RUNNER_QUICK_PROMPT_WINDOW_H_
