#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

// Structure for monitor enumeration
struct MonitorEnumData {
  int monitorIndex;
  int targetIndex;
  RECT monitorRect;
  bool found;
  HMONITOR primaryMonitor;
};

// Monitor enumeration callback function
BOOL CALLBACK MonitorEnumProc(HMONITOR hMonitor, HDC hdcMonitor, LPRECT lprcMonitor, LPARAM dwData) {
  MonitorEnumData* data = reinterpret_cast<MonitorEnumData*>(dwData);
  
  // Get monitor info to check if it's primary
  MONITORINFOEX monitorInfo;
  monitorInfo.cbSize = sizeof(MONITORINFOEX);
  GetMonitorInfo(hMonitor, &monitorInfo);
  
  // Skip primary monitor
  if (monitorInfo.dwFlags & MONITORINFOF_PRIMARY) {
    data->primaryMonitor = hMonitor;
    return TRUE; // Continue enumeration
  }
  
  // Count non-primary monitors
  if (data->monitorIndex == data->targetIndex) {
    data->monitorRect = *lprcMonitor;
    data->found = true;
    return FALSE; // Stop enumeration when found
  }
  
  data->monitorIndex++;
  return TRUE; // Continue enumeration
}

// Get first non-primary monitor (index 0) position
Win32Window::Point GetFirstNonPrimaryMonitorPosition() {
  MonitorEnumData data;
  data.monitorIndex = 0;
  data.targetIndex = 0;
  data.found = false;
  data.primaryMonitor = NULL;
  
  // Enumerate all monitors, skipping primary
  EnumDisplayMonitors(NULL, NULL, MonitorEnumProc, reinterpret_cast<LPARAM>(&data));
  
  if (data.found) {
    // Return top-left coordinates of first non-primary monitor
    return Win32Window::Point(
      static_cast<unsigned int>(data.monitorRect.left + 10),
      static_cast<unsigned int>(data.monitorRect.top + 10)
    );
  }
  
  // If no non-primary monitor found, return default value
  return Win32Window::Point(10, 10);
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  // Place window on first non-primary monitor (index 0)
  Win32Window::Point origin = GetFirstNonPrimaryMonitorPosition();
  Win32Window::Size size(2560, 1600);
  if (!window.Create(L"flutter_k1_app", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
