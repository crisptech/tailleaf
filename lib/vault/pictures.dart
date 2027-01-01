import 'dart:io';
import 'dart:typed_data';

import 'note_file.dart';
import 'note_files.dart';
import 'picture_name.dart';

/// The pictures that notes show. Each is written once and never changed, so there is
/// nothing to merge, and its name proves that it is complete.
class Pictures {
  Pictures(this._files);

  final NoteFiles _files;

  /// Pictures are made much smaller before they get here. This only keeps another
  /// device from filling the memory.
  static const largest = 16 << 20;

  /// Those that are there but cannot be used. Another device may still have them.
  final _broken = <PictureName>{};

  bool has(PictureName name) => !_broken.contains(name) && _files.exists(name.path);

  /// The file, or null if it is not here or damaged.
  Uint8List? read(PictureName name) {
    try {
      if (!_files.exists(name.path)) return null;
      final bytes = _files.read(name.path);
      if (matches(name, bytes)) {
        _broken.remove(name);
        return bytes;
      }
    } on FileSystemException {
      if (!_files.exists(name.path)) return null;
    }
    _broken.add(name);
    return null;
  }

  /// Whether [bytes] are exactly the picture called [name].
  static bool matches(PictureName name, Uint8List bytes) =>
      bytes.length <= largest && nameOf(bytes) == name;

  /// Null if [bytes] are no picture that can be stored.
  static PictureName? nameOf(Uint8List bytes) {
    final kind = kindOf(bytes);
    return kind == null
        ? null
        : PictureName.make(hashBytes(bytes), kind.width, kind.height, kind.type);
  }

  /// Stores a picture. Null if [bytes] are none, or it is too large.
  PictureName? add(Uint8List bytes) {
    if (bytes.length > largest) return null;
    final name = nameOf(bytes);
    if (name == null) return null;
    if (read(name) == null) _write(name, bytes);
    return name;
  }

  /// Stores a picture from another device. False if it is not what [name] says.
  bool put(PictureName name, Uint8List bytes) {
    if (!matches(name, bytes)) return false;
    _write(name, bytes);
    return true;
  }

  void _write(PictureName name, Uint8List bytes) {
    _files.write(name.path, bytes);
    _broken.remove(name);
  }

  /// What the first bytes of a file say about it.
  static ({String type, int width, int height})? kindOf(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    if (bytes.length >= 24 &&
        data.getUint32(0) == 0x89504E47 &&
        data.getUint32(4) == 0x0D0A1A0A &&
        data.getUint32(12) == 0x49484452) {
      return (type: 'png', width: data.getUint32(16), height: data.getUint32(20));
    }
    if (bytes.length < 4 || data.getUint16(0) != 0xFFD8) return null;
    for (var at = 2; at + 9 <= bytes.length;) {
      if (bytes[at] != 0xFF) return null;
      final marker = bytes[at + 1];
      if (marker == 0xFF) {
        at++;
        continue;
      }
      // Every start of a frame, but not the tables between them.
      if (marker >= 0xC0 && marker <= 0xCF && !const [0xC4, 0xC8, 0xCC].contains(marker)) {
        return (type: 'jpg', width: data.getUint16(at + 7), height: data.getUint16(at + 5));
      }
      if (marker == 0xD9 || marker == 0xDA) return null;
      at += 2 + data.getUint16(at + 2);
    }
    return null;
  }
}
