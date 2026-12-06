#ifndef RUNNER_QUICK_PROMPT_WINDOW_H_
#define RUNNER_QUICK_PROMPT_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>
#include <string>

// Dedicated frameless, transparent, always-on-top floating Quick-Prompt window
// hosted alongside the main Polyglot FlutterWindow.
//
// Owns a lightweight secondary FlutterViewController running the Dart
// `quickPromptMain` entrypoint and bridges messages in-process with the main
// engine over `polyglot/quick_prompt_host` <-> `polyglot/quick_prompt_panel`.
class QuickPromptWindow {
 public:
  QuickPromptWindow(HWND main_hwnd, flutter::BinaryMessenger* main_messenger);
  ~QuickPromptWindow();

  QuickPromptWindow(const QuickPromptWindow&) = delete;
  QuickPromptWindow& operator=(const QuickPromptWindow&) = delete;

  // Attaches the `polyglot/quick_prompt_host` MethodChannel on the main engine.
  void RegisterMainChannel();

  // Tears down the secondary engine and native window cleanly on app shutdown.
  void Destroy();

 private:
  static constexpr UINT kMsgAsyncResize = WM_APP + 101;
  static constexpr UINT kMsgAsyncShow = WM_APP + 102;
  static constexpr UINT kMsgAsyncHide = WM_APP + 103;
  static constexpr UINT kMsgAsyncStartDrag = WM_APP + 104;

  bool EnsureCreated(int logical_width, int logical_height);
  void ApplyDwmStyling();
  void PositionOnCursorMonitor(int logical_width, int logical_height);
  void ShowNow(int logical_width, int logical_height);
  void HideNow(bool restore_previous_focus);
  void ResizeNow(int logical_width, int logical_height);
  void FocusMainWindow();
  void PushStateToPanel(const std::string& state_json);
  void HandleDroppedFiles(HDROP drop_handle);

  void HandleMainMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void HandlePanelMethodCall(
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

  HWND main_hwnd_ = nullptr;
  flutter::BinaryMessenger* main_messenger_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      main_channel_;

  HWND hwnd_ = nullptr;
  HWND child_hwnd_ = nullptr;
  HWND previous_foreground_hwnd_ = nullptr;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      panel_channel_;

  bool panel_ready_ = false;
  bool is_visible_ = false;
  bool pending_show_ = false;
  int logical_width_ = 660;
  int logical_height_ = 250;
  std::string latest_state_json_;
};

#endif  // RUNNER_QUICK_PROMPT_WINDOW_H_
