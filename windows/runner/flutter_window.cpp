#include "flutter_window.h"

#include <propsys.h>
#include <shellapi.h>
#include <shlobj.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include <flutter/standard_method_codec.h>

namespace {

// What BitLocker says about the drive at |root|, such as "C:\\". 1 is on, 2 is
// off, 3 and 4 are in between, 5 is paused. 0 if Windows does not say.
int DriveProtection(const std::string& root) {
  const std::wstring path(root.begin(), root.end());
  PROPERTYKEY key;
  IShellItem2* item = nullptr;
  int state = 0;
  if (SUCCEEDED(PSGetPropertyKeyFromName(L"System.Volume.BitLockerProtection",
                                         &key)) &&
      SUCCEEDED(SHCreateItemFromParsingName(path.c_str(), nullptr,
                                            IID_PPV_ARGS(&item)))) {
    item->GetInt32(key, &state);
    item->Release();
  }
  return state;
}

// Opens a web or mail address with the program Windows uses for it.
bool OpenAddress(const std::string& address) {
  if (address.rfind("https://", 0) != 0 && address.rfind("http://", 0) != 0 &&
      address.rfind("mailto:", 0) != 0) {
    return false;
  }
  const int length = MultiByteToWideChar(CP_UTF8, 0, address.c_str(), -1,
                                         nullptr, 0);
  std::wstring wide(length, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, address.c_str(), -1, wide.data(), length);
  const auto result = ShellExecuteW(nullptr, L"open", wide.c_str(), nullptr,
                                    nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(result) > 32;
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
  channel_ = std::make_unique<flutter::MethodChannel<>>(
      flutter_controller_->engine()->messenger(), "tailleaf/device",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    const bool* dark = std::get_if<bool>(call.arguments());
    if (call.method_name() == "dark" && dark != nullptr) {
      SetDarkFrame(*dark);
      result->Success();
      return;
    }
    if (call.method_name() == "close") {
      // As if the owner closed it. Flutter's own way to exit takes 6 s here.
      ::PostMessage(GetHandle(), WM_CLOSE, 0, 0);
      result->Success();
      return;
    }
    const std::string* text = std::get_if<std::string>(call.arguments());
    if (call.method_name() == "protection" && text != nullptr) {
      result->Success(flutter::EncodableValue(DriveProtection(*text)));
    } else if (call.method_name() == "open" && text != nullptr) {
      result->Success(flutter::EncodableValue(OpenAddress(*text)));
    } else {
      result->NotImplemented();
    }
  });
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
  channel_ = nullptr;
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
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
