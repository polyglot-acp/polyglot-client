#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>
#include <windows.h>

#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <string>
#include <vector>

#include "flutter_window.h"
#include "quick_prompt_window.h"
#include "utils.h"
#include "webview_cef/webview_cef_plugin_c_api.h"

namespace {

bool HasFlag(const std::vector<std::string>& args, const char* flag) {
  return std::find(args.begin(), args.end(), flag) != args.end();
}

bool IsCefSubprocess(const std::vector<std::string>& args) {
  constexpr const char* kTypePrefix = "--type=";
  for (const auto& arg : args) {
    if (arg.rfind(kTypePrefix, 0) == 0) {
      return true;
    }
  }
  return false;
}

HWND ParseParentHwnd(const std::vector<std::string>& args) {
  constexpr const char* kPrefix = "--qp-parent-hwnd=";
  const size_t prefix_len = std::char_traits<char>::length(kPrefix);
  for (const auto& arg : args) {
    if (arg.rfind(kPrefix, 0) == 0) {
      const std::string raw = arg.substr(prefix_len);
      if (!raw.empty()) {
        const long long parsed = std::strtoll(raw.c_str(), nullptr, 10);
        if (parsed != 0) {
          return reinterpret_cast<HWND>(static_cast<intptr_t>(parsed));
        }
      }
    }
  }
  return nullptr;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // Isolated child-process mode for the dedicated frameless floating
  // Quick-Prompt window (strictly one FlutterDesktopEngine per OS process).
  // Handled BEFORE initCEFProcesses() so `--quick-prompt-panel` never triggers
  // delay-loading of webview_cef_plugin.dll / libcef.dll (~260 MB).
  if (HasFlag(command_line_arguments, "--quick-prompt-panel")) {
    ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    HWND parent_hwnd = ParseParentHwnd(command_line_arguments);
    QuickPromptWindow quick_prompt(parent_hwnd,
                                   std::move(command_line_arguments));
    if (!quick_prompt.Create()) {
      ::CoUninitialize();
      return EXIT_FAILURE;
    }

    ::MSG msg;
    while (::GetMessage(&msg, nullptr, 0, 0)) {
      ::TranslateMessage(&msg);
      ::DispatchMessage(&msg);
    }

    quick_prompt.Destroy();
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  // Only initialize CEF eagerly when spawned as a CEF helper subprocess
  // (`--type=gpu-process`, `--type=renderer`, `--type=utility`, etc.).
  // The main GUI process lazily registers CEF on demand via `polyglot/cef_host`
  // so `webview_cef_plugin.dll` / `libcef.dll` (~260 MB) and its DXGI VSync
  // thread stay completely unloaded until the built-in browser is actually used.
  if (IsCefSubprocess(command_line_arguments)) {
    int cef_exit_code = initCEFProcesses(instance);
    if (cef_exit_code >= 0) {
      return cef_exit_code;
    }
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  constexpr unsigned int kInitialWidth = 1200;
  constexpr unsigned int kInitialHeight = 780;
  unsigned int origin_x = 80;
  unsigned int origin_y = 60;
  HMONITOR monitor = MonitorFromPoint({0, 0}, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO monitor_info{};
  monitor_info.cbSize = sizeof(monitor_info);
  if (GetMonitorInfo(monitor, &monitor_info)) {
    const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
    const double scale = dpi > 0 ? dpi / 96.0 : 1.0;
    const double work_w =
        (monitor_info.rcWork.right - monitor_info.rcWork.left) / scale;
    const double work_h =
        (monitor_info.rcWork.bottom - monitor_info.rcWork.top) / scale;
    if (work_w > kInitialWidth) {
      origin_x = static_cast<unsigned int>(
          monitor_info.rcWork.left / scale + (work_w - kInitialWidth) / 2.0);
    }
    if (work_h > kInitialHeight) {
      origin_y = static_cast<unsigned int>(
          monitor_info.rcWork.top / scale + (work_h - kInitialHeight) / 2.0);
    }
  }
  Win32Window::Point origin(origin_x, origin_y);
  Win32Window::Size size(kInitialWidth, kInitialHeight);
  if (!window.Create(L"Polyglot", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
    if (window.IsCefPluginRegistered()) {
      handleWndProcForCEF(msg.hwnd, msg.message, msg.wParam, msg.lParam);
    }
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
