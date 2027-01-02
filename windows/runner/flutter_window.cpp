#include "flutter_window.h"

#include <propsys.h>
#include <shellapi.h>
#include <shlobj.h>

#include <optional>
#include <thread>

#include "flutter/generated_plugin_registrant.h"
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>

#include "network.h"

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

std::wstring Wide(const std::string& text) {
  const int length = MultiByteToWideChar(
      CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0);
  std::wstring wide(length, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      wide.data(), length);
  return wide;
}

bool IsSet(const wchar_t* variable) {
  return GetEnvironmentVariableW(variable, nullptr, 0) > 0;
}

// Marks a WM_CLOSE that really ends the app.
constexpr WPARAM kQuit = 1;

// Brings work of another thread back to the one of the window.
constexpr UINT kDoneMessage = WM_APP + 3;

// An address of this computer came or went.
constexpr UINT kNetworkMessage = WM_APP + 4;

// The timer that waits until no more of these come.
constexpr UINT_PTR kNetworkTimer = 2;

// The timer of a window that starts hidden.
constexpr UINT_PTR kNoIcon = 1;

// Opens a web or mail address with the program Windows uses for it.
bool OpenAddress(const std::string& address) {
  if (address.rfind("https://", 0) != 0 && address.rfind("http://", 0) != 0 &&
      address.rfind("mailto:", 0) != 0) {
    return false;
  }
  const auto result = ShellExecuteW(nullptr, L"open", Wide(address).c_str(),
                                    nullptr, nullptr, SW_SHOWNORMAL);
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
    if (call.method_name() == "lockable" && dark != nullptr) {
      lockable_ = *dark;
      if (tray_ != nullptr) {
        tray_->set_lockable(lockable_);
      }
      result->Success();
      return;
    }
    if (call.method_name() == "close") {
      // As if the owner closed it. Flutter's own way to exit takes 6 s here.
      Quit();
      result->Success();
      return;
    }
    if (call.method_name() == "show") {
      Open();
      result->Success();
      return;
    }
    if (call.method_name() == "networks") {
      ReadNetworks(std::move(result));
      return;
    }
    if (call.method_name() == "networkSettings") {
      ::ShellExecuteW(nullptr, L"open", L"ms-settings:network-status", nullptr,
                      nullptr, SW_SHOWNORMAL);
      result->Success();
      return;
    }
    if (call.method_name() == "pastePictures") {
      pictures::Pasted pasted = pictures::ReadClipboard(GetHandle());
      if (pasted.empty()) {
        result->Success();
      } else {
        PreparePictures(std::move(pasted.files), std::move(pasted.picture),
                        std::move(result));
      }
      return;
    }
    const auto* list =
        std::get_if<flutter::EncodableList>(call.arguments());
    if (call.method_name() == "readPictures" && list != nullptr) {
      std::vector<std::wstring> paths;
      for (const auto& entry : *list) {
        if (const auto* path = std::get_if<std::string>(&entry)) {
          paths.push_back(Wide(*path));
        }
      }
      PreparePictures(std::move(paths), {}, std::move(result));
      return;
    }
    const std::string* text = std::get_if<std::string>(call.arguments());
    if (call.method_name() == "tray") {
      // With no text there is no icon. Benchmarks must not leave one either.
      const bool wanted = text != nullptr && (!IsSet(L"TAILLEAF_OFFSCREEN") ||
                                              IsSet(L"TAILLEAF_TRAY"));
      if (!wanted) {
        tray_ = nullptr;
      } else if (tray_ == nullptr) {
        tray_ = std::make_unique<Tray>(GetHandle());
        tray_->set_lockable(lockable_);
      }
      const bool there = wanted && tray_->Show(Wide(*text));
      result->Success(flutter::EncodableValue(there));
      if (start_hidden_) {
        there ? StayHidden() : Open();
      }
    } else if (call.method_name() == "tell" && text != nullptr) {
      // The first line is the title.
      const std::wstring all = Wide(*text);
      const size_t end = all.find(L'\n');
      if (tray_ != nullptr && end != std::wstring::npos) {
        tray_->Tell(all.substr(0, end), all.substr(end + 1));
      }
      result->Success();
    } else if (call.method_name() == "protection" && text != nullptr) {
      result->Success(flutter::EncodableValue(DriveProtection(*text)));
    } else if (call.method_name() == "open" && text != nullptr) {
      result->Success(flutter::EncodableValue(OpenAddress(*text)));
    } else {
      result->NotImplemented();
    }
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // The icon may be there before the first frame, or after it.
  const bool hidden = wcsstr(::GetCommandLineW(), L" --hidden") != nullptr;
  start_hidden_ = hidden;
  flutter_controller_->engine()->SetNextFrameCallback([this, hidden]() {
    if (!hidden) {
      this->Show();
    }
  });
  // It waits for the icon. A window without one must not stay hidden.
  if (start_hidden_) {
    ::SetTimer(GetHandle(), kNoIcon, 10000, nullptr);
  }

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::ReadNetworks(
    std::shared_ptr<flutter::MethodResult<>> result) {
  network::Watch(GetHandle(), kNetworkMessage);
  std::thread([window = GetHandle(), result = std::move(result)] {
    const bool com = SUCCEEDED(::CoInitializeEx(nullptr, COINIT_MULTITHREADED));
    flutter::EncodableList list;
    for (const auto& network : network::Read()) {
      using Value = flutter::EncodableValue;
      list.emplace_back(flutter::EncodableMap{
          {Value("id"), Value(network.id)},
          {Value("name"), Value(network.name)},
          {Value("private"), Value(network.is_private)},
          {Value("address"), Value(network.address)},
          {Value("prefix"), Value(network.prefix)},
      });
    }
    if (com) {
      ::CoUninitialize();
    }
    auto* answer = new std::function<void()>([result, list = std::move(list)] {
      result->Success(flutter::EncodableValue(list));
    });
    if (!::PostMessage(window, kDoneMessage, 0,
                       reinterpret_cast<LPARAM>(answer))) {
      delete answer;
    }
  }).detach();
}

void FlutterWindow::PreparePictures(
    std::vector<std::wstring> paths, pictures::Bytes pasted,
    std::shared_ptr<flutter::MethodResult<>> result) {
  std::thread([window = GetHandle(), paths = std::move(paths),
               pasted = std::move(pasted), result = std::move(result)] {
    const bool com = SUCCEEDED(::CoInitializeEx(nullptr, COINIT_MULTITHREADED));
    flutter::EncodableList ready;
    int failed = 0;
    const auto add = [&ready, &failed](pictures::Bytes picture) {
      if (picture.empty()) {
        failed++;
      } else {
        ready.emplace_back(std::move(picture));
      }
    };
    if (!pasted.empty()) {
      add(pictures::Prepare(pasted));
    }
    for (const auto& path : paths) {
      add(pictures::PrepareFile(path));
    }
    if (com) {
      ::CoUninitialize();
    }
    // Flutter takes answers only on the thread of the window.
    auto* answer = new std::function<void()>(
        [result, ready = std::move(ready), failed] {
          result->Success(flutter::EncodableValue(flutter::EncodableMap{
              {flutter::EncodableValue("pictures"),
               flutter::EncodableValue(ready)},
              {flutter::EncodableValue("failed"),
               flutter::EncodableValue(failed)},
          }));
        });
    if (!::PostMessage(window, kDoneMessage, 0,
                       reinterpret_cast<LPARAM>(answer))) {
      delete answer;
    }
  }).detach();
}

void FlutterWindow::StayHidden() {
  start_hidden_ = false;
  ::KillTimer(GetHandle(), kNoIcon);
  channel_->InvokeMethod("hidden", nullptr);
}

void FlutterWindow::Open() {
  HWND window = GetHandle();
  if (start_hidden_) {
    // The first time, it takes the place it had.
    start_hidden_ = false;
    ::KillTimer(window, kNoIcon);
    Show();
  }
  channel_->InvokeMethod("shown", nullptr);
  ::ShowWindow(window, ::IsIconic(window) ? SW_RESTORE : SW_SHOW);
  ::SetForegroundWindow(window);
}

void FlutterWindow::Quit() {
  ::PostMessage(GetHandle(), WM_CLOSE, kQuit, 0);
}

void FlutterWindow::AskToClose() {
  if (asking_) {
    return;
  }
  asking_ = true;
  // Flutter has a question for this too, but does not ask it if the process has
  // any other window, and Windows makes hidden ones for the keyboard.
  const auto close = [this] {
    may_close_ = true;
    Quit();
  };
  channel_->InvokeMethod(
      "quit", nullptr,
      std::make_unique<flutter::MethodResultFunctions<>>(
          [this, close](const flutter::EncodableValue* answer) {
            asking_ = false;
            const bool* yes = std::get_if<bool>(answer);
            if (yes == nullptr || *yes) {
              close();
            }
          },
          [close](const auto&, const auto&, const auto*) { close(); },
          // The app is not that far yet, so there is nothing to save.
          close));
}

void FlutterWindow::OnDestroy() {
  // The notes are saved and closed before the window goes. If something in
  // Windows or Flutter then keeps the process, it would still hold them, next to
  // a new start or an update.
  if (flutter_controller_) {
    std::thread([] {
      ::Sleep(3000);
      ::TerminateProcess(::GetCurrentProcess(), EXIT_SUCCESS);
    }).detach();
  }
  tray_ = nullptr;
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
  if (tray_ != nullptr) {
    switch (tray_->Handle(message, wparam, lparam)) {
      case Tray::Wish::kOpen:
        Open();
        return 0;
      case Tray::Wish::kNewNote:
        Open();
        channel_->InvokeMethod("newNote", nullptr);
        return 0;
      case Tray::Wish::kLock:
        channel_->InvokeMethod("lock", nullptr);
        return 0;
      case Tray::Wish::kQuit:
        Quit();
        return 0;
      case Tray::Wish::kNone:
        break;
    }
    if (message == WM_CLOSE && wparam != kQuit && !ending_ &&
        tray_->visible()) {
      ::ShowWindow(hwnd, SW_HIDE);
      channel_->InvokeMethod("hidden", nullptr);
      return 0;
    }
  }
  if (message == WM_CLOSE && channel_ != nullptr) {
    if (may_close_) {
      ::DestroyWindow(hwnd);
    } else {
      AskToClose();
    }
    return 0;
  }
  if (message == kDoneMessage) {
    const std::unique_ptr<std::function<void()>> answer(
        reinterpret_cast<std::function<void()>*>(lparam));
    if (flutter_controller_ && answer != nullptr) {
      (*answer)();
    }
    return 0;
  }
  if (message == kOpenMessage) {
    Open();
    return 0;
  }
  // Several of these come together.
  if (message == kNetworkMessage) {
    ::SetTimer(hwnd, kNetworkTimer, 1000, nullptr);
    return 0;
  }
  if (message == WM_TIMER && wparam == kNetworkTimer) {
    ::KillTimer(hwnd, kNetworkTimer);
    if (channel_ != nullptr) {
      channel_->InvokeMethod("network", nullptr);
    }
    return 0;
  }
  if (message == WM_TIMER && wparam == kNoIcon) {
    Open();
    return 0;
  }
  // Some computers say it only when they wake up again.
  if (message == WM_POWERBROADCAST && lockable_ && channel_ != nullptr &&
      (wparam == PBT_APMSUSPEND || wparam == PBT_APMRESUMEAUTOMATIC)) {
    channel_->InvokeMethod("lock", nullptr);
  }
  if (message == WM_ENDSESSION && wparam != FALSE) {
    ending_ = true;
    // An installer needs the files of the app and has no other way to say so.
    if ((lparam & ENDSESSION_CLOSEAPP) != 0) {
      if (channel_ != nullptr) {
        channel_->InvokeMethod("replaced", nullptr);
      }
      Quit();
    }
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
