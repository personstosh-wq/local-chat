// Local Chat's own copy of Flutter 3.27.0's flutter_window.cpp, with a tray icon added (Dec 28 2026), the
// way Action Desk has one. The build copies it over the generated file.
//   - The X hides the window to the tray; the app keeps running.
//   - A click on the icon brings the window back. Right-click: Open Local Chat, Exit.
//   - Started with --minimized (the sign-in shortcut), the window stays hidden and only the icon shows.
//   - If the icon cannot be added, everything behaves as before (X closes, --minimized sits on the taskbar).

#include "flutter_window.h"

#include <shellapi.h>

#include <cwchar>

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {
const UINT kTrayMessage = WM_APP + 1;  // what Windows sends this window for clicks on the tray icon
const UINT kTrayId = 1;
const UINT kMenuOpen = 1;
const UINT kMenuExit = 2;

bool StartedMinimized() {
  return wcsstr(::GetCommandLineW(), L"--minimized") != nullptr;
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

  taskbar_created_ = ::RegisterWindowMessageW(L"TaskbarCreated");  // sent when Explorer restarts
  AddTrayIcon();

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    // Started for the tray: the window stays hidden until the icon is clicked. With no tray icon to come
    // back from, Show() puts it on the taskbar instead (win32_window.cpp, patched in build.yml).
    if (!(StartedMinimized() && tray_added_)) {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::AddTrayIcon() {
  NOTIFYICONDATAW nid = {};
  nid.cbSize = sizeof(nid);
  nid.hWnd = GetHandle();
  nid.uID = kTrayId;
  nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  nid.uCallbackMessage = kTrayMessage;
  nid.hIcon = static_cast<HICON>(::LoadImageW(
      ::GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      ::GetSystemMetrics(SM_CXSMICON), ::GetSystemMetrics(SM_CYSMICON), LR_SHARED));
  wcscpy_s(nid.szTip, L"Local Chat");
  tray_added_ = ::Shell_NotifyIconW(NIM_ADD, &nid) != FALSE;
}

void FlutterWindow::RemoveTrayIcon() {
  if (!tray_added_) return;
  NOTIFYICONDATAW nid = {};
  nid.cbSize = sizeof(nid);
  nid.hWnd = GetHandle();
  nid.uID = kTrayId;
  ::Shell_NotifyIconW(NIM_DELETE, &nid);
  tray_added_ = false;
}

void FlutterWindow::ShowFromTray() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  ::ShowWindow(hwnd, ::IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
  ::SetForegroundWindow(hwnd);
}

void FlutterWindow::ShowTrayMenu() {
  HWND hwnd = GetHandle();
  HMENU menu = ::CreatePopupMenu();
  ::AppendMenuW(menu, MF_STRING, kMenuOpen, L"Open Local Chat");
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kMenuExit, L"Exit");
  POINT at;
  ::GetCursorPos(&at);
  ::SetForegroundWindow(hwnd);  // without this the menu does not close when you click elsewhere
  const UINT choice = static_cast<UINT>(::TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON, at.x, at.y, 0, hwnd, nullptr));
  ::PostMessageW(hwnd, WM_NULL, 0, 0);
  ::DestroyMenu(menu);

  if (choice == kMenuOpen) {
    ShowFromTray();
  } else if (choice == kMenuExit) {
    quitting_ = true;
    ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
  }
}

// The first time the window is closed to the tray, say so. Once ever, remembered in the registry.
void FlutterWindow::HintOnce() {
  if (!tray_added_) return;
  DWORD shown = 0;
  DWORD size = sizeof(shown);
  ::RegGetValueW(HKEY_CURRENT_USER, L"Software\\LocalChat", L"TrayHintShown", RRF_RT_REG_DWORD, nullptr,
                 &shown, &size);
  if (shown) return;
  shown = 1;
  ::RegSetKeyValueW(HKEY_CURRENT_USER, L"Software\\LocalChat", L"TrayHintShown", REG_DWORD, &shown,
                    sizeof(shown));
  NOTIFYICONDATAW nid = {};
  nid.cbSize = sizeof(nid);
  nid.hWnd = GetHandle();
  nid.uID = kTrayId;
  nid.uFlags = NIF_INFO;
  nid.dwInfoFlags = NIIF_INFO;
  wcscpy_s(nid.szInfoTitle, L"Local Chat is still running");
  wcscpy_s(nid.szInfo, L"It is in the system tray. Click the icon to bring it back; right-click it for Exit.");
  ::Shell_NotifyIconW(NIM_MODIFY, &nid);
}

void FlutterWindow::OnDestroy() {
  RemoveTrayIcon();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Tray icon first: the X hides to the tray, and clicks on the icon come in here.
  if (taskbar_created_ && message == taskbar_created_) {
    tray_added_ = false;
    AddTrayIcon();  // Explorer restarted and forgot every icon
    return 0;
  }
  if (message == WM_CLOSE && tray_added_ && !quitting_) {
    ::ShowWindow(hwnd, SW_HIDE);  // an answer being written carries on
    HintOnce();
    return 0;
  }
  if (message == kTrayMessage) {
    const UINT what = LOWORD(lparam);
    if (what == WM_LBUTTONUP || what == WM_LBUTTONDBLCLK) {
      ShowFromTray();
    } else if (what == WM_RBUTTONUP) {
      ShowTrayMenu();
    }
    return 0;
  }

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
