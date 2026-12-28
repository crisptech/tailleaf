#ifndef RUNNER_TRAY_H_
#define RUNNER_TRAY_H_

#include <windows.h>
#include <shellapi.h>

#include <string>

// The icon next to the clock.
class Tray {
 public:
  // Sent to the window when something happens to the icon.
  static constexpr UINT kMessage = WM_APP + 1;

  enum class Wish { kNone, kOpen, kNewNote, kLock, kQuit };

  explicit Tray(HWND window);
  ~Tray();

  // Shows the icon, or gives it a new text. False if Windows has no place for
  // it, for example because the taskbar is not there.
  bool Show(const std::wstring& text);

  // Says something once, next to the icon.
  void Tell(const std::wstring& title, const std::wstring& text);

  // What the owner wants, if |message| is about the icon. May show the menu.
  Wish Handle(UINT message, WPARAM wparam, LPARAM lparam);

  // Whether the menu offers to lock the notes.
  void set_lockable(bool lockable) { lockable_ = lockable; }

  bool visible() const { return visible_; }

 private:
  NOTIFYICONDATAW Data() const;
  Wish Menu(int x, int y);

  HWND window_;
  HICON icon_;
  std::wstring text_;
  bool visible_ = false;
  bool lockable_ = false;

  // Explorer sends this when it made a new taskbar, without any icons.
  const UINT new_taskbar_;
};

#endif  // RUNNER_TRAY_H_
