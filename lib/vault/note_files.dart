import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'note_file.dart';
import 'picture_name.dart';

/// Tells whether a file changed, without reading it.
typedef Stamp = ({int size, int modified});

/// The files behind a vault. Paths are relative, with forward slashes, whatever
/// the files are really called.
///
/// What goes wrong with a file is a [FileSystemException].
abstract class NoteFiles {
  Directory get root;

  static const trashFolder = '.trash';

  /// Every note that is not deleted. [known] are paths from earlier, which may
  /// save work.
  Map<String, Stamp> list(Iterable<String> known);

  bool exists(String path);

  /// Null if there is no such file.
  Stamp? stamp(String path);

  Uint8List read(String path);

  /// Replaces the file as [writeAtomically] does, or makes it.
  void write(String path, List<int> bytes);

  /// Makes an empty file. False if there is one already, which is left alone.
  bool claim(String path);

  /// [to] may be a file from [claim]. If this fails, [from] is still there.
  void move(String from, String to);

  /// Fine if it is gone already.
  void remove(String path);

  void setModified(String path, DateTime time);

  /// The deleted notes, and when their files last changed.
  List<(String, DateTime)> trash();

  /// The paths of all pictures. They are not in [list].
  List<String> pictures();
}

bool isNotePath(String path) => p.extension(path).toLowerCase() == '.md';

/// One Markdown file for each note, at the same path.
class PlainFiles implements NoteFiles {
  PlainFiles(this.root);

  @override
  final Directory root;

  File file(String path) {
    final full = p.normalize(p.join(root.path, path));
    if (!p.isWithin(root.path, full)) {
      throw FileSystemException('This is outside the notes folder', path);
    }
    return File(full);
  }

  static Stamp _stamp(FileStat stat) =>
      (size: stat.size, modified: stat.modified.millisecondsSinceEpoch);

  @override
  Map<String, Stamp> list(Iterable<String> known) {
    final found = <String, Stamp>{};
    void visit(Directory folder) {
      final List<FileSystemEntity> entries;
      try {
        entries = folder.listSync(followLinks: false);
      } on FileSystemException {
        // Gone or locked. Its notes stay listed only if the folder is there.
        return;
      }
      for (final entry in entries) {
        if (p.basename(entry.path).startsWith('.')) continue;
        if (entry is Directory) {
          visit(entry);
        } else if (entry is File && isNotePath(entry.path)) {
          found[p.posix.joinAll(p.split(p.relative(entry.path, from: root.path)))] =
              _stamp(entry.statSync());
        }
      }
    }

    visit(root);
    return found;
  }

  @override
  bool exists(String path) => file(path).existsSync();

  @override
  Stamp? stamp(String path) {
    final stat = file(path).statSync();
    return stat.type == FileSystemEntityType.file ? _stamp(stat) : null;
  }

  @override
  Uint8List read(String path) => file(path).readAsBytesSync();

  @override
  void write(String path, List<int> bytes) {
    final target = file(path);
    target.parent.createSync(recursive: true);
    writeAtomically(target, bytes);
  }

  @override
  bool claim(String path) {
    final target = file(path);
    target.parent.createSync(recursive: true);
    try {
      target.createSync(exclusive: true);
      return true;
    } on FileSystemException {
      if (!target.existsSync()) rethrow;
      return false;
    }
  }

  @override
  void move(String from, String to) {
    final target = file(to);
    target.parent.createSync(recursive: true);
    insist(() => file(from).renameSync(target.path));
  }

  @override
  void remove(String path) {
    final old = file(path);
    if (old.existsSync()) insist(old.deleteSync);
  }

  @override
  void setModified(String path, DateTime time) => file(path).setLastModifiedSync(time);

  @override
  List<(String, DateTime)> trash() {
    final folder = Directory(p.join(root.path, NoteFiles.trashFolder));
    if (!folder.existsSync()) return const [];
    return [
      for (final entry in folder.listSync(followLinks: false))
        if (entry is File && isNotePath(entry.path))
          (
            p.posix.join(NoteFiles.trashFolder, p.basename(entry.path)),
            entry.statSync().modified,
          ),
    ];
  }

  @override
  List<String> pictures() {
    final folder = Directory(p.join(root.path, PictureName.folder));
    if (!folder.existsSync()) return const [];
    return [
      for (final entry in folder.listSync(followLinks: false))
        if (entry is File)
          ?PictureName.parse('${PictureName.folder}/${p.basename(entry.path)}')?.path,
    ];
  }
}
