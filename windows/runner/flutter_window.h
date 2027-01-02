#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <functional>
#include <memory>

#include "pictures.h"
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

  // The icon is there, so a window that started hidden may stay so.
  void StayHidden();

  // Ends the app, also if closing the window only hides it.
  void Quit();

  // Makes pictures ready for a note on a thread of its own, and answers |result| with
  // them. |paths| are files, |pasted| is a picture that was copied.
  void PreparePictures(
      std::vector<std::wstring> paths, pictures::Bytes pasted,
      std::shared_ptr<flutter::MethodResult<>> result);

  // Answers |result| with the networks that this computer is in, and from then on tells
  // the app when that may have changed.
  void ReadNetworks(std::shared_ptr<flutter::MethodResult<>> result);

  // Lets the app save first. The window closes when it says so.
  void AskToClose();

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

  // An update opened the app while nobody used it.
  bool start_hidden_ = false;

  // The app was asked whether it may close, and said yes.
  bool asking_ = false;
  bool may_close_ = false;

  // Windows or an installer ends the app.
  bool ending_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
