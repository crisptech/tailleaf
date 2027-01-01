#ifndef RUNNER_PICTURES_H_
#define RUNNER_PICTURES_H_

#include <windows.h>

#include <cstdint>
#include <string>
#include <vector>

// Makes pictures ready for notes with the codecs of Windows: upright, no side longer
// than 2560 pixels, as JPEG or PNG, and without anything a camera wrote into the file,
// such as the place where a photo was taken.
namespace pictures {

using Bytes = std::vector<uint8_t>;

// What the clipboard holds: a picture as a file in memory, or the names of files.
struct Pasted {
  Bytes picture;
  std::vector<std::wstring> files;

  bool empty() const { return picture.empty() && files.empty(); }
};

// Reads the clipboard. Empty if it holds text, which is then what was meant.
Pasted ReadClipboard(HWND window);

// The picture in |file| or in the file |path|, ready for a note. Empty if it is none.
// COM has to be there on this thread.
Bytes Prepare(const Bytes& file);
Bytes PrepareFile(const std::wstring& path);

}  // namespace pictures

#endif  // RUNNER_PICTURES_H_
