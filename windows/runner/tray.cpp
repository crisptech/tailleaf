#include "tray.h"

#include <strsafe.h>
#include <windowsx.h>

#include "resource.h"

Tray::Tray(HWND window)
    : window_(window),
      new_taskbar_(RegisterWindowMessageW(L"TaskbarCreated")) {
  const UINT dpi = GetDpiForWindow(window);
  icon_ = static_cast<HICON>(LoadImageW(
      GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      GetSystemMetricsForDpi(SM_CXSMICON, dpi),
      GetSystemMetricsForDpi(SM_CYSMICON, dpi), LR_DEFAULTCOLOR));
}

Tray::~Tray() {
  if (visible_) {
    NOTIFYICONDATAW data = Data();
    Shell_NotifyIconW(NIM_DELETE, &data);
  }
  DestroyIcon(icon_);
}

NOTIFYICONDATAW Tray::Data() const {
  NOTIFYICONDATAW data{sizeof(data)};
  data.hWnd = window_;
  data.uID = 1;
  return data;
}

bool Tray::Show(const std::wstring& text) {
  text_ = text;
  NOTIFYICONDATAW data = Data();
  data.uFlags = NIF_TIP | NIF_SHOWTIP | NIF_ICON | NIF_MESSAGE;
  data.uCallbackMessage = kMessage;
  data.hIcon = icon_;
  StringCchCopyW(data.szTip, ARRAYSIZE(data.szTip), text.c_str());
  if (visible_ && Shell_NotifyIconW(NIM_MODIFY, &data)) {
    return true;
  }
  visible_ = Shell_NotifyIconW(NIM_ADD, &data) != FALSE;
  if (visible_) {
    data.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &data);
  }
  return visible_;
}

void Tray::Tell(const std::wstring& title, const std::wstring& text) {
  if (!visible_) {
    return;
  }
  NOTIFYICONDATAW data = Data();
  data.uFlags = NIF_INFO;
  data.dwInfoFlags = NIIF_USER | NIIF_NOSOUND | NIIF_RESPECT_QUIET_TIME;
  StringCchCopyW(data.szInfoTitle, ARRAYSIZE(data.szInfoTitle), title.c_str());
  StringCchCopyW(data.szInfo, ARRAYSIZE(data.szInfo), text.c_str());
  Shell_NotifyIconW(NIM_MODIFY, &data);
}

Tray::Wish Tray::Handle(UINT message, WPARAM wparam, LPARAM lparam) {
  if (message == new_taskbar_) {
    visible_ = false;
    Show(text_);
    return Wish::kNone;
  }
  if (message != kMessage) {
    return Wish::kNone;
  }
  switch (LOWORD(lparam)) {
    case NIN_SELECT:
    case NIN_KEYSELECT:
    case NIN_BALLOONUSERCLICK:
      return Wish::kOpen;
    case WM_CONTEXTMENU:
      return Menu(GET_X_LPARAM(wparam), GET_Y_LPARAM(wparam));
    default:
      return Wish::kNone;
  }
}

Tray::Wish Tray::Menu(int x, int y) {
  HMENU menu = CreatePopupMenu();
  AppendMenuW(menu, MF_STRING, static_cast<UINT>(Wish::kOpen),
              L"&Open Tailleaf");
  AppendMenuW(menu, MF_STRING, static_cast<UINT>(Wish::kNewNote), L"&New note");
  if (lockable_) {
    AppendMenuW(menu, MF_STRING, static_cast<UINT>(Wish::kLock), L"&Lock");
  }
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, static_cast<UINT>(Wish::kQuit), L"&Quit");
  SetMenuDefaultItem(menu, static_cast<UINT>(Wish::kOpen), FALSE);
  // Without this the menu stays when the owner clicks elsewhere.
  SetForegroundWindow(window_);
  const UINT align = GetSystemMetrics(SM_MENUDROPALIGNMENT) != 0
                         ? TPM_RIGHTALIGN
                         : TPM_LEFTALIGN;
  const int chosen =
      TrackPopupMenuEx(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | align, x, y,
                       window_, nullptr);
  PostMessageW(window_, WM_NULL, 0, 0);
  DestroyMenu(menu);
  return static_cast<Wish>(chosen);
}
