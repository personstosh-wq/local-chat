#ifndef RUNNER_ONE_AT_A_TIME_H_
#define RUNNER_ONE_AT_A_TIME_H_

// Only one Local Chat at a time (Dec 28 2026). With the window able to hide in the tray, starting the app
// again from the Start menu would otherwise open a second copy beside the hidden one. A second start
// brings the first one's window back and ends. build.yml adds the call to main.cpp.

#include <windows.h>

#include <cwchar>

inline bool LocalChatAlreadyRunning() {
  // Kept until the program ends: that is what marks this copy as the running one.
  static HANDLE only_one = ::CreateMutexW(nullptr, TRUE, L"LocalChat.OneAtATime");
  if (!only_one || ::GetLastError() != ERROR_ALREADY_EXISTS) return false;
  ::EnumWindows(
      [](HWND hwnd, LPARAM) -> BOOL {
        wchar_t cls[64] = {0};
        wchar_t title[64] = {0};
        ::GetClassNameW(hwnd, cls, 64);
        ::GetWindowTextW(hwnd, title, 64);
        if (wcscmp(cls, L"FLUTTER_RUNNER_WIN32_WINDOW") == 0 && wcsncmp(title, L"Local Chat", 10) == 0) {
          ::ShowWindow(hwnd, ::IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
          ::SetForegroundWindow(hwnd);
          return FALSE;
        }
        return TRUE;
      },
      0);
  return true;
}

#endif  // RUNNER_ONE_AT_A_TIME_H_
