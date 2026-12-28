#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // A second start shows the window that is there. Two apps on one notes folder
  // would sync twice. Benchmarks and tests are left alone.
  if (::GetEnvironmentVariableW(L"TAILLEAF_OFFSCREEN", nullptr, 0) == 0 &&
      ::GetEnvironmentVariableW(L"TAILLEAF_VAULT_DIR", nullptr, 0) == 0) {
    ::CreateMutexW(nullptr, FALSE, L"Local\\CrispTech.Tailleaf");
    if (::GetLastError() == ERROR_ALREADY_EXISTS) {
      HWND other = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Tailleaf");
      if (other != nullptr) {
        // It may be hidden in the tray, so it has to show itself.
        DWORD process = 0;
        ::GetWindowThreadProcessId(other, &process);
        ::AllowSetForegroundWindow(process);
        ::PostMessage(other, FlutterWindow::kOpenMessage, 0, 0);
        return EXIT_SUCCESS;
      }
    }
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  // Flutter's older renderer. It starts in about half the time here, and typing
  // and scrolling are faster too. Numbers: docs/bench/README.md.
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Tailleaf", origin, size)) {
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
