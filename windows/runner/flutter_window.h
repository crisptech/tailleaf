#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "tray.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Sent by a second start of the app: the owner wants to see this window.
  static constexpr UINT kOpenMessage = WM_APP + 2;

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
  // Shows the window again, from the tray or the taskbar.
  void Open();

  // Ends the app, also if closing the window only hides it.
  void Quit();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Lets the app set the theme of the frame.
  std::unique_ptr<flutter::MethodChannel<>> channel_;

  // The icon next to the clock. While it is there, closing the window hides it.
  std::unique_ptr<Tray> tray_;

  // The notes are encrypted and open.
  bool lockable_ = false;

  // Windows or an installer ends the app.
  bool ending_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
