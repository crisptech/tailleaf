import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import '../sync/merge.dart';
import 'key_file.dart';
import 'note_file.dart';
import 'note_files.dart';
import 'note_index.dart';
import 'note_links.dart';
import 'picture_name.dart';
import 'pictures.dart';
import 'sealed_files.dart';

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

/// How the notes are kept on this device.
class Protection {
  const Protection({required this.sealed, this.damaged = 0, this.strays = 0});

  /// Whether they are encrypted.
  final bool sealed;

  /// Encrypted files that cannot be opened.
  final int damaged;

  /// Readable notes that another program put into the folder.
  final int strays;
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

/// A note on its way into a private folder.
class MovingNote {
  const MovingNote({
    required this.path,
    required this.bytes,
    required this.hash,
    required this.modified,
    required this.pictures,
  });

  final String path;
  final Uint8List bytes;
  final String hash;
  final int modified;

  /// By their names in the note.
  final Map<String, Uint8List> pictures;
}

/// A folder of notes: Markdown files, or encrypted ones if there are [keys].
///
/// All calls block, so the app uses this from another isolate through
/// `VaultService`.
class Vault {
  Vault(this.root, File indexFile, {this.keys})
      : files = keys == null
            ? PlainFiles(root)
            : SealedFiles(root, VaultPlace(root: root.path, index: '').sealedFolder, keys),
        _index = _open(root, indexFile, keys);

  static NoteIndex _open(Directory root, File indexFile, VaultKeys? keys) {
    root.createSync(recursive: true);
    return NoteIndex.open(indexFile, key: keys?.index);
  }

  static const trashFolder = NoteFiles.trashFolder;

  final Directory root;
  final NoteFiles files;

  /// Null if the notes are plain files.
  final VaultKeys? keys;

  bool get isSealed => keys != null;

  final NoteIndex _index;

  /// Paths that changed since sync last looked.
  final touched = <String>{};

  /// Notes that sync moved, and to where, so that an open note can follow.
  final moved = <String, String>{};

  /// Which device changed a note last, for the words around a joined change.
  final writers = <String, String>{};

  void close() => _index.close();

  // -------------------------------------------------------------------- list

  List<NoteSummary> list() => _index.all();

  NoteSummary? summary(String path) => _index.summary(path);

  List<NoteSummary> search(String query) => _index.search(query);

  /// The notes that link to the one at [path].
  List<NoteSummary> linkedFrom(String path) => _index.linkedFrom(_follow(path));

  List<NoteTag> tags() => _index.tags();

  /// The note that was open last. Only for encrypted notes: its name must not
  /// stand in the settings then.
  String? get lastNote => _index.memo('last');
  set lastNote(String? path) => _index.setMemo('last', path);

  /// Files that cannot be opened with these keys.
  int get damaged => switch (files) { SealedFiles(:final damaged) => damaged.length, _ => 0 };

  /// Brings the index up to date with the files. Returns true if anything
  /// changed.
  bool refresh() {
    if (!root.existsSync()) {
      // A drive that is not connected must not look like deleted notes.
      throw const VaultException('The notes folder cannot be found.');
    }
    final known = _index.stamps();
    final Map<String, Stamp> found;
    try {
      found = files.list(known.keys);
    } on FileSystemException catch (e) {
      throw VaultException('The notes cannot be listed: ${e.osError?.message ?? e.message}');
    }
    final changed = [
      for (final MapEntry(key: path, value: stamp) in found.entries)
        if (known.remove(path) != stamp) (path, stamp),
    ];
    if (changed.isEmpty && known.isEmpty) return false;
    _index.transaction(() {
      for (final (path, stamp) in changed) {
        try {
          _remember(path, files.read(path), stamp);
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

  /// Reads [path] again after it was written or moved here.
  void _rememberNow(String path) => _remember(path, files.read(path), files.stamp(path)!);

  void _remember(String path, List<int> bytes, Stamp stamp) {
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
      modified: stamp.modified,
      size: stamp.size,
      hash: hashBytes(bytes),
      body: text,
    );
  }

  // -------------------------------------------------------------------- edit

  /// Where the note that was at [path] is now, if sync moved it.
  String _follow(String path) {
    for (var i = 0; i < 9 && moved[path] != null && !files.exists(path); i++) {
      path = moved[path]!;
    }
    return path;
  }

  OpenNote open(String path) {
    path = _follow(path);
    final List<int> bytes;
    try {
      bytes = files.read(path);
    } on DamagedFile {
      throw const VaultException('This note is damaged and cannot be opened. Its file was left untouched.');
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
    final folder = p.posix.dirname(path);
    final name = p.posix.basenameWithoutExtension(path);
    List<int>? current;
    try {
      if (files.exists(path)) current = files.read(path);
    } on DamagedFile {
      final copy = _claim(folder == '.' ? '' : folder, '$name (my copy)');
      return SaveResult(_write(copy, content), conflict: copy);
    }
    if (current == null || hashBytes(current) != note.hash) {
      if (current != null && _sameBytes(current, content.encode())) {
        return SaveResult(OpenNote(path: path, content: content, hash: hashBytes(current)));
      }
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
    writers.remove(path);
    try {
      files.write(path, bytes);
    } on FileSystemException catch (e) {
      throw VaultException('The note could not be saved: ${e.osError?.message ?? e.message}');
    }
    try {
      _remember(path, bytes, files.stamp(path)!);
    } on SqliteException {
      // The note itself is saved. The next refresh sees that the index is behind.
    }
    return OpenNote(path: path, content: content, hash: hashBytes(bytes));
  }

  /// Creates an empty file with a free name, so that no two notes can ever get
  /// the same one, and returns its path.
  String _claim(String folder, String name) {
    for (var i = 1;; i++) {
      final path = p.posix.join(folder, i == 1 ? '$name.md' : '$name $i.md');
      // Names that differ only in capitals are one file on Windows.
      if (_index.has(path)) continue;
      try {
        if (files.claim(path)) return path;
      } on FileSystemException catch (e) {
        throw VaultException('The note could not be saved: ${e.osError?.message ?? e.message}');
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
    var name = fileNameFor(describe(note.content.text, 'Untitled').title);
    if (name == 'Untitled') return note;
    // It may begin with a link to a note that does not exist yet, and must not take its name.
    if (mentionsIn(note.content.text).links.contains(keyOf(name))) name = '$name note';
    final folder = p.posix.dirname(note.path);
    final path = _claim(folder == '.' ? '' : folder, name);
    try {
      files.move(note.path, path);
    } on FileSystemException {
      // Nothing is lost: the note keeps its old name.
      files.remove(path);
      return note;
    }
    _index.transaction(() {
      _forget(note.path);
      _rememberNow(path);
    });
    return OpenNote(path: path, content: note.content, hash: note.hash);
  }

  /// Moves a note to the trash folder inside the vault. Returns where it went.
  String delete(String path) {
    path = _follow(path);
    if (!files.exists(path)) {
      _forget(path);
      throw const VaultException('This note was already gone.');
    }
    final target = _claim(trashFolder, p.posix.basenameWithoutExtension(path));
    try {
      files.move(path, target);
    } on FileSystemException catch (e) {
      files.remove(target);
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
    final known = _index.trash();
    final found = <(String, String, DateTime)>[];
    try {
      for (final (path, modified) in files.trash()) {
        final (from, at) = known[path] ?? (p.posix.basename(path), modified);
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
        text = NoteText.decode(files.read(path)).text;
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
      files.move(trashed, target);
    } on FileSystemException catch (e) {
      files.remove(target);
      throw VaultException('The note could not be restored: ${e.osError?.message ?? e.message}');
    }
    _rememberNow(target);
    try {
      _index.untrashed(trashed);
    } on SqliteException {
      // An entry without a file is never shown.
    }
    return target;
  }

  // ---------------------------------------------------------------- pictures

  late final pictures = Pictures(files);

  /// Stores a picture and returns the line of a note that shows it.
  String addPicture(Uint8List bytes) {
    final PictureName? name;
    try {
      name = pictures.add(bytes);
    } on FileSystemException catch (e) {
      throw VaultException('The picture could not be saved: ${e.osError?.message ?? e.message}');
    }
    if (name == null) throw const VaultException('That is not a picture that can be used here.');
    return name.markdown;
  }

  /// The file of a picture, or null if it is not here.
  Uint8List? picture(String path) {
    final name = PictureName.parse(path);
    return name == null ? null : pictures.read(name);
  }

  /// The pictures that notes show and that are not here. Only those of the note at
  /// [path], if it is given.
  List<PictureName> missingPictures([String? path]) => [
        for (final name in _index.pictures(path))
          if (PictureName.parse(name) case final picture? when !pictures.has(picture)) picture,
      ];

  /// The pictures that the note at [path] shows.
  List<PictureName> picturesOf(String path) =>
      [for (final name in _index.pictures(path)) ?PictureName.parse(name)];

  // ------------------------------------------------------------------ moving

  /// The note at [path] with the pictures it shows. Those that are not here are left
  /// out, and the note then has to stay.
  MovingNote take(String path) {
    final Uint8List bytes;
    try {
      look(path);
      bytes = files.read(path);
    } on FileSystemException catch (e) {
      throw VaultException('It could not be read: ${e.osError?.message ?? e.message}');
    }
    final pictures = <String, Uint8List>{};
    for (final name in picturesOf(path)) {
      final bytes = this.pictures.read(name);
      if (bytes == null) {
        throw const VaultException('A picture of this note is not on this device yet.');
      }
      pictures[name.path] = bytes;
    }
    return MovingNote(
      path: path,
      bytes: bytes,
      hash: hashBytes(bytes),
      modified: modifiedOf(path) ?? DateTime.now().millisecondsSinceEpoch,
      pictures: pictures,
    );
  }

  /// Removes a note for good, without a copy in the trash, because it is somewhere else
  /// now. Its pictures go as well, unless another note shows them. Call [scrub] later.
  void purge(String path) {
    final only = picturesOf(path).toSet();
    _index.setMemo('scrub', 'yes');
    files.remove(path);
    if (lastNote == path) lastNote = null;
    _forget(path);
    writers.remove(path);
    moved.removeWhere((from, to) => from == path || to == path);
    only.removeWhere((name) => _index.shows(name));
    if (only.isEmpty) return;
    for (final (deleted, _) in files.trash()) {
      try {
        final text = NoteText.decode(files.read(deleted)).text;
        only.removeAll({for (final name in PictureName.all(text)) ?PictureName.parse(name)});
      } on FormatException {
        // Not text, so it shows nothing.
      } on FileSystemException {
        // Nobody can tell what it shows, so the pictures stay.
        return;
      }
    }
    for (final name in only) {
      files.remove(name.path);
    }
  }

  /// A database keeps what was removed from it until it needs the room. This writes it
  /// anew, without what was in [purge]d notes.
  void scrub() {
    _index
      ..setMemo('scrub', null)
      ..scrub();
  }

  /// Whether something was [purge]d since the last [scrub], even before a restart.
  bool get needsScrub => _index.memo('scrub') != null;

  // -------------------------------------------------------------------- sync

  /// Whether there is a note at [path], whatever the capitals.
  bool has(String path) => _index.has(path) || exists(path);

  /// The hash of every known note, by path.
  Map<String, String> hashes() => _index.hashes();

  String? hashOf(String path) => _index.hashOf(path);

  /// When the note at [path] was last changed, in milliseconds since 1970.
  int? modifiedOf(String path) => _index.modifiedOf(path);

  /// The same for all notes.
  Map<String, int> modifiedTimes() =>
      _index.stamps().map((path, stamp) => MapEntry(path, stamp.modified));

  /// Gives the note at [path] another date. Its text stays as it is.
  void setModified(String path, int modified) {
    final now = _index.modifiedOf(path);
    if (now == null || (now - modified).abs() < sameTime) return;
    try {
      files.setModified(path, DateTime.fromMillisecondsSinceEpoch(modified));
      _index.setModified(path, files.stamp(path)!.modified);
    } on FileSystemException {
      // Only the order in the list.
    }
  }

  /// Some systems keep only whole seconds.
  static const sameTime = 2000;

  bool exists(String path) => files.exists(path);

  Uint8List read(String path) => files.read(path);

  /// Looks at one file right now, in case it was just changed.
  void look(String path) {
    final stamp = files.stamp(path);
    if (stamp == null) {
      if (_index.hashOf(path) != null) _forget(path);
      return;
    }
    final bytes = files.read(path);
    if (hashBytes(bytes) != _index.hashOf(path)) _remember(path, bytes, stamp);
  }

  /// Writes a version from another device.
  void put(String path, List<int> bytes, DateTime modified) {
    files.write(path, bytes);
    try {
      files.setModified(path, modified);
    } on FileSystemException {
      // Only the order in the list.
    }
    _remember(path, bytes, files.stamp(path)!);
  }

  void rename(String from, String to) {
    files.move(from, to);
    _forget(from);
    _rememberNow(to);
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
