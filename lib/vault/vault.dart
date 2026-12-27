import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../sync/merge.dart';
import 'note_file.dart';
import 'note_index.dart';

/// A note that is open for editing.
class OpenNote {
  const OpenNote({required this.path, required this.content, required this.hash, this.source});

  final String path;
  final NoteText content;

  /// Of the file this text came from. Saving checks it, so that a change made
  /// by another program is never overwritten.
  final String hash;

  /// Where the last change came from, such as "on Phone". Null if not from sync.
  final String? source;
}

/// The result of saving. The text of [note] differs from what was given if the
/// file had been changed by something else and both changes were joined.
class SaveResult {
  const SaveResult(this.note, {this.conflict});

  final OpenNote note;

  /// The path of an extra copy, made because the changes could not be joined.
  final String? conflict;
}

class VaultException implements Exception {
  const VaultException(this.message);

  /// For people, not for a log.
  final String message;

  @override
  String toString() => message;
}

/// A folder of Markdown files.
///
/// All calls block, so the app uses this from another isolate through
/// `VaultService`.
class Vault {
  Vault(this.root, File indexFile) : _index = _open(root, indexFile);

  static NoteIndex _open(Directory root, File indexFile) {
    root.createSync(recursive: true);
    return NoteIndex.open(indexFile);
  }

  static const trashFolder = '.trash';

  final Directory root;
  final NoteIndex _index;

  /// Paths that changed since sync last looked.
  final touched = <String>{};

  /// Notes that sync moved, and to where, so that an open note can follow.
  final moved = <String, String>{};

  /// Which device changed a note last, for the words around a joined change.
  final writers = <String, String>{};

  void close() => _index.close();

  File _file(String path) {
    final full = p.normalize(p.join(root.path, path));
    if (!p.isWithin(root.path, full)) {
      throw VaultException('"$path" is outside the notes folder.');
    }
    return File(full);
  }

  static bool _isNote(String path) =>
      p.extension(path).toLowerCase() == '.md' &&
      !p.split(path).any((part) => part.startsWith('.'));

  // -------------------------------------------------------------------- list

  List<NoteSummary> list() => _index.all();

  List<NoteSummary> search(String query) => _index.search(query);

  /// Brings the index up to date with the files. Returns true if anything
  /// changed.
  bool refresh() {
    final known = _index.stamps();
    final changed = <(String, FileStat)>[];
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
        } else if (entry is File && _isNote(entry.path)) {
          final path = p.posix.joinAll(p.split(p.relative(entry.path, from: root.path)));
          final stat = entry.statSync();
          final before = known.remove(path);
          if (before == null ||
              before.size != stat.size ||
              before.modified != stat.modified.millisecondsSinceEpoch) {
            changed.add((path, stat));
          }
        }
      }
    }

    if (!root.existsSync()) {
      // A drive that is not connected must not look like deleted notes.
      throw const VaultException('The notes folder cannot be found.');
    }
    visit(root);
    if (changed.isEmpty && known.isEmpty) return false;
    _index.transaction(() {
      for (final (path, stat) in changed) {
        try {
          _remember(path, _file(path).readAsBytesSync(), stat);
        } on FileSystemException {
          // Locked right now. The next refresh gets it.
        }
      }
      known.keys.forEach(_forget);
    });
    return true;
  }

  void _forget(String path) {
    _index.remove(path);
    touched.add(path);
  }

  void _remember(String path, List<int> bytes, FileStat stat) {
    touched.add(path);
    moved.remove(path);
    final name = p.basenameWithoutExtension(path);
    String text;
    try {
      text = NoteText.decode(bytes).text;
    } on FormatException {
      text = '';
    }
    final (:title, :snippet) = describe(text, name);
    _index.put(
      path: path,
      title: title,
      snippet: snippet,
      modified: stat.modified.millisecondsSinceEpoch,
      size: stat.size,
      hash: hashBytes(bytes),
      body: text,
    );
  }

  // -------------------------------------------------------------------- edit

  /// Where the note that was at [path] is now, if sync moved it.
  String _follow(String path) {
    for (var i = 0; i < 9 && moved[path] != null && !_file(path).existsSync(); i++) {
      path = moved[path]!;
    }
    return path;
  }

  OpenNote open(String path) {
    path = _follow(path);
    final List<int> bytes;
    try {
      bytes = _file(path).readAsBytesSync();
    } on FileSystemException {
      throw const VaultException('This note cannot be read. It may have been moved or deleted.');
    }
    try {
      return OpenNote(
        path: path,
        content: NoteText.decode(bytes),
        hash: hashBytes(bytes),
        source: writers[path],
      );
    } on FormatException {
      throw const VaultException('This file is not UTF-8 text, so it was left untouched.');
    }
  }

  /// Makes a new file. It gets its real name from [nameAfterTitle] later.
  OpenNote create(String text, {String folder = ''}) {
    final content = NoteText(text);
    final path = _claim(folder, 'Untitled');
    return _write(path, content);
  }

  /// Saves [text] into [note], if it differs.
  SaveResult save(OpenNote note, String text) {
    if (text == note.content.text) return SaveResult(note);
    final content = note.content.withText(text);
    final path = _follow(note.path);
    final file = _file(path);
    List<int>? current;
    if (file.existsSync()) current = file.readAsBytesSync();
    if (current == null || hashBytes(current) != note.hash) {
      if (current != null && _sameBytes(current, content.encode())) {
        return SaveResult(OpenNote(path: path, content: content, hash: hashBytes(current)));
      }
      final folder = p.posix.dirname(path);
      final name = p.posix.basenameWithoutExtension(path);
      if (current == null) {
        return SaveResult(_write(_claim(folder == '.' ? '' : folder, name), content));
      }
      final NoteText theirs;
      try {
        theirs = NoteText.decode(current);
      } on FormatException {
        final copy = _claim(folder == '.' ? '' : folder, '$name (my copy)');
        return SaveResult(_write(copy, content), conflict: copy);
      }
      final joined = mergeTexts(note.content.text, text, theirs.text,
          source: writers[path] ?? 'in another program');
      return SaveResult(_write(path, theirs.withText(joined)));
    }
    return SaveResult(_write(path, content));
  }

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  OpenNote _write(String path, NoteText content) {
    final bytes = content.encode();
    final file = _file(path);
    writers.remove(path);
    try {
      writeAtomically(file, bytes);
    } on FileSystemException catch (e) {
      throw VaultException('The note could not be saved: ${e.osError?.message ?? e.message}');
    }
    try {
      _remember(path, bytes, file.statSync());
    } on SqliteException {
      // The note itself is saved. The next refresh sees that the index is behind.
    }
    return OpenNote(path: path, content: content, hash: hashBytes(bytes));
  }

  /// Creates an empty file with a free name, so that no two notes can ever get
  /// the same one, and returns its path.
  String _claim(String folder, String name) {
    _file(p.posix.join(folder, '$name.md')).parent.createSync(recursive: true);
    for (var i = 1;; i++) {
      final path = p.posix.join(folder, i == 1 ? '$name.md' : '$name $i.md');
      final file = _file(path);
      // Names that differ only in capitals are one file on Windows.
      if (_index.has(path)) continue;
      try {
        file.createSync(exclusive: true);
        return path;
      } on FileSystemException catch (e) {
        if (!file.existsSync()) {
          throw VaultException('The note could not be saved: ${e.osError?.message ?? e.message}');
        }
      }
    }
  }

  /// Gives a note that is still called "Untitled" the name of its first line.
  /// Other notes keep their name, so links from other programs keep working.
  OpenNote nameAfterTitle(OpenNote note) {
    final now = _follow(note.path);
    if (now != note.path) return OpenNote(path: now, content: note.content, hash: note.hash);
    final base = p.posix.basenameWithoutExtension(note.path);
    if (!RegExp(r'^Untitled( \d+)?$').hasMatch(base)) return note;
    final name = fileNameFor(describe(note.content.text, 'Untitled').title);
    if (name == 'Untitled') return note;
    final folder = p.posix.dirname(note.path);
    final path = _claim(folder == '.' ? '' : folder, name);
    try {
      _move(note.path, path);
    } on FileSystemException {
      // Nothing is lost: the note keeps its old name.
      _file(path).deleteSync();
      return note;
    }
    _index.transaction(() {
      _forget(note.path);
      final file = _file(path);
      _remember(path, file.readAsBytesSync(), file.statSync());
    });
    return OpenNote(path: path, content: note.content, hash: note.hash);
  }

  void _move(String from, String to) {
    for (var attempt = 1;; attempt++) {
      try {
        _file(from).renameSync(_file(to).path);
        return;
      } on FileSystemException {
        if (attempt == 6) rethrow;
        sleep(Duration(milliseconds: 40 * attempt));
      }
    }
  }

  /// Moves a note to the trash folder inside the vault. Returns where it went.
  String delete(String path) {
    path = _follow(path);
    if (!_file(path).existsSync()) {
      _forget(path);
      throw const VaultException('This note was already gone.');
    }
    final target = _claim(trashFolder, p.posix.basenameWithoutExtension(path));
    try {
      _move(path, target);
    } on FileSystemException catch (e) {
      _file(target).deleteSync();
      throw VaultException('The note could not be deleted: ${e.osError?.message ?? e.message}');
    }
    _forget(path);
    try {
      _index.trashed(target, path, DateTime.now());
    } on SqliteException {
      // It is listed all the same, by its name and the time of its last change.
    }
    return target;
  }

  /// How many deleted notes [trash] lists.
  static const trashShown = 300;

  /// The deleted notes, the last one first. Empty ones are left out.
  List<TrashedNote> trash() {
    final folder = Directory(p.join(root.path, trashFolder));
    if (!folder.existsSync()) return const [];
    final known = _index.trash();
    final found = <(String, String, DateTime)>[];
    try {
      for (final entry in folder.listSync(followLinks: false)) {
        if (entry is! File || p.extension(entry.path).toLowerCase() != '.md') continue;
        final path = p.posix.join(trashFolder, p.basename(entry.path));
        final (from, at) = known[path] ?? (p.basename(entry.path), entry.statSync().modified);
        found.add((path, from, at));
      }
    } on FileSystemException catch (e) {
      throw VaultException('The trash cannot be read: ${e.osError?.message ?? e.message}');
    }
    found.sort((a, b) => b.$3.compareTo(a.$3));
    final notes = <TrashedNote>[];
    for (final (path, from, at) in found) {
      if (notes.length == trashShown) break;
      String text;
      try {
        text = NoteText.decode(_file(path).readAsBytesSync()).text;
        if (text.trim().isEmpty) continue;
      } on FormatException {
        text = '';
      } on FileSystemException {
        continue;
      }
      final (:title, :snippet) = describe(text, p.basenameWithoutExtension(path));
      notes.add(TrashedNote(path: path, from: from, title: title, snippet: snippet, deleted: at));
    }
    return notes;
  }

  /// Undoes [delete]. Returns the path, which differs from [path] if a new note
  /// took that name.
  String restore(String trashed, String path) {
    final folder = p.posix.dirname(path);
    final target = _claim(folder == '.' ? '' : folder, p.posix.basenameWithoutExtension(path));
    try {
      _move(trashed, target);
    } on FileSystemException catch (e) {
      _file(target).deleteSync();
      throw VaultException('The note could not be restored: ${e.osError?.message ?? e.message}');
    }
    final file = _file(target);
    _remember(target, file.readAsBytesSync(), file.statSync());
    try {
      _index.untrashed(trashed);
    } on SqliteException {
      // An entry without a file is never shown.
    }
    return target;
  }

  // -------------------------------------------------------------------- sync

  /// The hash of every known note, by path.
  Map<String, String> hashes() => _index.hashes();

  String? hashOf(String path) => _index.hashOf(path);

  bool exists(String path) => _file(path).existsSync();

  Uint8List read(String path) => _file(path).readAsBytesSync();

  /// Looks at one file right now, in case it was just changed.
  void look(String path) {
    final file = _file(path);
    final stat = file.statSync();
    if (stat.type != FileSystemEntityType.file) {
      if (_index.hashOf(path) != null) _forget(path);
      return;
    }
    final bytes = file.readAsBytesSync();
    if (hashBytes(bytes) != _index.hashOf(path)) _remember(path, bytes, stat);
  }

  /// Writes a version from another device.
  void put(String path, List<int> bytes, DateTime modified) {
    final file = _file(path);
    file.parent.createSync(recursive: true);
    writeAtomically(file, bytes);
    try {
      file.setLastModifiedSync(modified);
    } on FileSystemException {
      // Only the order in the list.
    }
    _remember(path, bytes, file.statSync());
  }

  void rename(String from, String to) {
    _file(to).parent.createSync(recursive: true);
    _move(from, to);
    final file = _file(to);
    _forget(from);
    _remember(to, file.readAsBytesSync(), file.statSync());
  }

  /// A name close to [path] that no note has.
  String freePath(String path) {
    final folder = p.posix.dirname(path);
    final name = p.posix.basenameWithoutExtension(path);
    for (var i = 2;; i++) {
      final next = p.posix.normalize(p.posix.join(folder, '$name $i.md'));
      if (!_index.has(next) && !exists(next)) return next;
    }
  }

  /// [path] from another device, made safe: inside this folder, not hidden, and
  /// with a name that works on Windows.
  static String safePath(String path) {
    final parts = [
      for (final part in path.split('/'))
        if (part.isNotEmpty && part != '.' && part != '..') part,
    ];
    if (parts.isEmpty) return 'Untitled.md';
    final name = parts.removeLast();
    final base = name.toLowerCase().endsWith('.md') ? name.substring(0, name.length - 3) : name;
    return p.posix.joinAll([...parts.map(fileNameFor), '${fileNameFor(base)}.md']);
  }
}
