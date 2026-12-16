#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <algorithm>
#include <string>

#include "flutter_window.h"
#include "utils.h"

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
  int sw = GetSystemMetrics(SM_CXSCREEN);
  int sh = GetSystemMetrics(SM_CYSCREEN);
  int w = 1360, h = 860, x = (sw - w) / 2, y = (sh - h) / 2;
  if (w > sw - 40) { w = std::max(980, sw - 40); x = 20; }
  if (h > sh - 80) { h = std::max(640, sh - 80); y = 20; }
  // 读取上次窗口位置与尺寸：%APPDATA%\ForgeAI\window.ini
  wchar_t appdata[MAX_PATH] = {0};
  std::wstring ini;
  if (GetEnvironmentVariableW(L"APPDATA", appdata, MAX_PATH) > 0) {
    ini = std::wstring(appdata) + L"\\ForgeAI\\window.ini";
    int iw = GetPrivateProfileIntW(L"window", L"w", 0, ini.c_str());
    int ih = GetPrivateProfileIntW(L"window", L"h", 0, ini.c_str());
    int ix = GetPrivateProfileIntW(L"window", L"x", -99999, ini.c_str());
    int iy = GetPrivateProfileIntW(L"window", L"y", -99999, ini.c_str());
    if (iw >= 980 && ih >= 640) { w = iw; h = ih; }
    // 仅当窗口标题栏仍在可见屏幕范围内才恢复位置
    if (ix > -9000 && iy > -9000 && ix < sw - 120 && iy < sh - 80 &&
        ix + w > 120 && iy + h > 80) { x = ix; y = iy; }
  }
  Win32Window::Point origin(x, y);
  Win32Window::Size size(w, h);
  if (!window.Create(L"ForgeAI", origin, size)) {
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
