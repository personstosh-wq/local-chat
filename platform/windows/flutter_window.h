#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

// Local Chat's own copy of Flutter 3.27.0's flutter_window.h, with a tray icon added (Dec 28 2026).
// The build copies it over the generated file. If the Flutter version in build.yml changes, compare this
// with the newly generated file first.

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>

#include "win32_window.h"

// A window that hosts a Flutter view and keeps an icon in the system tray.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // Tray icon: the X hides the window to it, a click brings the window back, right-click has Open and Exit.
  void AddTrayIcon();
  void RemoveTrayIcon();
  void ShowFromTray();
  void ShowTrayMenu();
  void HintOnce();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  bool tray_added_ = false;
  bool quitting_ = false;      // Exit was chosen on the tray menu: this close is a real one
  UINT taskbar_created_ = 0;   // the message Windows sends when Explorer restarts
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
