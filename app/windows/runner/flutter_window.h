#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  // Whether the delay-loaded `webview_cef_plugin.dll` has been registered on
  // demand for the built-in browser.
  bool IsCefPluginRegistered() const { return cef_plugin_registered_; }

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void RegisterHostChannel();
  bool EnsureCefPluginRegistered();
  void ShowCuOverlay(uint32_t argb);
  void HideCuOverlay();
  void DestroyCuOverlay();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Lightweight host channel exposing main HWND and window focus helpers to
  // the isolated child-process Quick-Prompt coordinator (no second engine here).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      quick_prompt_host_channel_;

  // Zero-idle-CPU native click-through screen border overlay channel (`M4-K`).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      cu_overlay_channel_;
  HWND cu_overlay_hwnd_ = nullptr;

  // On-demand CEF registration channel so `libcef.dll` (~260 MB) stays unloaded
  // until the user actually initializes the built-in browser.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      cef_host_channel_;
  bool cef_plugin_registered_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
