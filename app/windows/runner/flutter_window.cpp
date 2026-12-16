#include "flutter_window.h"

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"


namespace {
std::wstring WindowIniPath() {
  wchar_t appdata[MAX_PATH] = {0};
  if (GetEnvironmentVariableW(L"APPDATA", appdata, MAX_PATH) == 0) return L"";
  std::wstring dir = std::wstring(appdata) + L"\\ForgeAI";
  CreateDirectoryW(dir.c_str(), nullptr);
  return dir + L"\\window.ini";
}

void SaveWindowPlacement(HWND hwnd) {
  if (!IsWindow(hwnd) || IsIconic(hwnd) || IsZoomed(hwnd)) return;
  RECT r;
  if (!GetWindowRect(hwnd, &r)) return;
  int w = r.right - r.left, h = r.bottom - r.top;
  if (w < 400 || h < 300) return;
  std::wstring ini = WindowIniPath();
  if (ini.empty()) return;
  wchar_t buf[32];
  wsprintfW(buf, L"%d", (int)r.left); WritePrivateProfileStringW(L"window", L"x", buf, ini.c_str());
  wsprintfW(buf, L"%d", (int)r.top); WritePrivateProfileStringW(L"window", L"y", buf, ini.c_str());
  wsprintfW(buf, L"%d", w); WritePrivateProfileStringW(L"window", L"w", buf, ini.c_str());
  wsprintfW(buf, L"%d", h); WritePrivateProfileStringW(L"window", L"h", buf, ini.c_str());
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

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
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
    case WM_GETMINMAXINFO: {
      MINMAXINFO* info = reinterpret_cast<MINMAXINFO*>(lparam);
      info->ptMinTrackSize.x = 980;
      info->ptMinTrackSize.y = 640;
      return 0;
    }
    case WM_EXITSIZEMOVE:
      SaveWindowPlacement(hwnd);
      break;
    case WM_DESTROY:
      SaveWindowPlacement(hwnd);
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
