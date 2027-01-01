import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sodium/sodium_sumo.dart';

import '../sync/sync_book.dart';
import 'key_file.dart';
import 'note_file.dart';
import 'note_files.dart';
import 'note_index.dart';
import 'picture_name.dart';
import 'sealed_files.dart';
import 'vault.dart' show VaultException;

typedef Progress = void Function(int done, int all);

/// Turns encryption on and off. Nothing else may use the vault meanwhile.
///
/// The app can be stopped at any moment. Each way has one step, a rename, that
/// decides. Before it, the old files count and the new ones are thrown away.
/// After it, the new files count and the rest is finished at the next start.
/// A file is only removed once its copy was read back from the disk.
class Converter {
  Converter(this.place, this.sodium);

  final VaultPlace place;
  final SodiumSumo sodium;

  late final _root = Directory(place.root);

  /// Readable notes on their way back: being written, and complete.
  late final _fresh = Directory(p.join(place.root, '.plain-new'));
  late final _ready = Directory(p.join(place.root, '.plain-ready'));

  SealedFiles _sealed(VaultKeys keys) => SealedFiles(_root, place.sealedFolder, keys);

  /// All readable notes, the deleted ones too, and pictures.
  static List<String> _plainNotes(PlainFiles files) => [
        ...files.list(const []).keys,
        for (final (path, _) in files.trash()) path,
        ...files.pictures(),
      ];

  static bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Puts [bytes] at [path], or beside it if something else is there. If the same
  /// is there already, nothing happens. Reads it back.
  static void _put(NoteFiles files, String path, Uint8List bytes, DateTime modified) {
    if (PictureName.parse(path) != null) return _putPicture(files, path, bytes);
    final folder = p.posix.dirname(path);
    final name = p.posix.basenameWithoutExtension(path);
    for (var i = 1;; i++) {
      final next = i == 1 ? path : p.posix.normalize(p.posix.join(folder, '$name $i.md'));
      if (files.exists(next)) {
        try {
          if (_same(files.read(next), bytes)) return;
        } on DamagedFile {
          // It stays, and this note gets another name.
        }
        continue;
      }
      files.write(next, bytes);
      try {
        files.setModified(next, modified);
      } on FileSystemException {
        // Only the order in the list.
      }
      if (!_same(files.read(next), bytes)) {
        throw const VaultException('The disk did not keep a note as it was written.');
      }
      return;
    }
  }

  /// The name of a picture means its content, so whatever else is there is damaged.
  static void _putPicture(NoteFiles files, String path, Uint8List bytes) {
    try {
      if (files.exists(path) && _same(files.read(path), bytes)) return;
    } on FileSystemException {
      // Replaced below.
    }
    files.write(path, bytes);
    if (!_same(files.read(path), bytes)) {
      throw const VaultException('The disk did not keep a picture as it was written.');
    }
  }

  static void _removeDatabase(String? path) {
    if (path == null) return;
    for (final suffix in ['', '-wal', '-shm', '.damaged', '.damaged-wal', '.damaged-shm']) {
      final file = File('$path$suffix');
      if (file.existsSync()) insist(file.deleteSync);
    }
  }

  /// The sync book, and where deleted notes were.
  void _copyDatabases({required VaultKeys keys, required bool seal}) {
    // Each pair is a file and its key.
    void copy(String file, String key, void Function(File, String?, File, String?) work) {
      final sealed = File(VaultPlace.sealed(file)), plain = File(file);
      final (old, oldKey) = seal ? (plain, null) : (sealed, key);
      final (next, nextKey) = seal ? (sealed, key) : (plain, null);
      if (!old.existsSync()) return;
      _removeDatabase(next.path);
      diskStep();
      work(old, oldKey, next, nextKey);
    }

    if (place.book case final book?) {
      copy(book, keys.book, (old, oldKey, next, nextKey) {
        final from = SyncBook.open(old, key: oldKey), to = SyncBook.open(next, key: nextKey);
        try {
          to.copyFrom(from);
        } finally {
          from.close();
          to.close();
        }
      });
    }
    copy(place.index, keys.index, (old, oldKey, next, nextKey) {
      final from = NoteIndex.open(old, key: oldKey), to = NoteIndex.open(next, key: nextKey);
      try {
        for (final MapEntry(key: path, value: (origin, at)) in from.trash().entries) {
          to.trashed(path, origin, at);
        }
      } finally {
        from.close();
        to.close();
      }
    });
  }

  // --------------------------------------------------------------------- on

  /// Encrypts everything. Returns the recovery key.
  String turnOn(String passphrase, {Progress? onProgress}) {
    tidy();
    if (place.readKey() != null) throw const VaultException('The notes are encrypted already.');

    final data = SecureKey.random(sodium, 32);
    final (file, recovery) = KeyFile.lock(sodium, data, passphrase);
    // What is on the disk must open again, not only what is in the memory.
    file.write(place.newKey);
    final written = KeyFile.read(place.newKey);
    if (written == null ||
        written.unlock(sodium, passphrase) != data ||
        written.unlock(sodium, recovery) != data) {
      throw const VaultException('The disk did not keep the key as it was written.');
    }
    final keys = VaultKeys(sodium, data);
    data.dispose();
    try {
      place.sealedFolder.createSync(recursive: true);
      final plain = PlainFiles(_root), sealed = _sealed(keys);
      final notes = _plainNotes(plain);
      for (final (i, path) in notes.indexed) {
        onProgress?.call(i, notes.length);
        _put(sealed, path, plain.read(path), _modified(plain, path));
      }
      _copyDatabases(keys: keys, seal: true);

      file.clearing(true).write(place.newKey);
      insist(() => place.newKey.renameSync(place.key.path));
      if (place.keyCopy case final copy?) file.write(File(copy));
      finishTurningOn(keys);
      onProgress?.call(notes.length, notes.length);
      return recovery;
    } finally {
      keys.dispose();
    }
  }

  static DateTime _modified(NoteFiles files, String path) =>
      DateTime.fromMillisecondsSinceEpoch(files.stamp(path)!.modified);

  /// Removes what is still readable after [turnOn].
  void finishTurningOn(VaultKeys keys) {
    absorb(keys);
    _removeDatabase(place.index);
    _removeDatabase(place.book);
    final file = place.readKey();
    if (file != null) place.writeKey(file.clearing(false));
  }

  /// Readable notes in the folder of an encrypted vault, for example from another
  /// program.
  int get strays => _plainNotes(PlainFiles(_root)).length;

  /// Encrypts readable notes that are in the folder, and removes them.
  void absorb(VaultKeys keys) {
    final plain = PlainFiles(_root), sealed = _sealed(keys);
    for (final path in _plainNotes(plain)) {
      _put(sealed, path, plain.read(path), _modified(plain, path));
      plain.remove(path);
    }
    // The names of folders say something as well. Others' files keep theirs.
    void clean(Directory folder) {
      for (final entry in folder.listSync(followLinks: false).whereType<Directory>()) {
        if (p.basename(entry.path).startsWith('.') &&
            p.basename(entry.path) != NoteFiles.trashFolder) {
          continue;
        }
        if (p.equals(entry.path, place.sealedFolder.path)) continue;
        clean(entry);
        if (entry.listSync().isEmpty) entry.deleteSync();
      }
    }

    clean(_root);
  }

  /// Throws away what an unfinished [turnOn] made. The readable notes are all
  /// still there.
  void _dropSealed() {
    _dropSealedFiles();
    _removeDatabase(VaultPlace.sealed(place.index));
    if (place.book case final book?) _removeDatabase(VaultPlace.sealed(book));
    insist(place.newKey.deleteSync);
  }

  void _dropSealedFiles() {
    final folder = place.sealedFolder;
    if (!folder.existsSync()) return;
    for (final entry in folder.listSync(recursive: true).whereType<File>()) {
      if (p.extension(entry.path) == SealedFiles.extension ||
          p.basename(entry.path).startsWith('.')) {
        insist(entry.deleteSync);
      }
    }
    for (final name in [NoteFiles.trashFolder, PictureName.folder]) {
      final inside = Directory(p.join(folder.path, name));
      if (inside.existsSync() && inside.listSync().isEmpty) inside.deleteSync();
    }
    if (folder.listSync().isEmpty) folder.deleteSync();
  }

  // -------------------------------------------------------------------- off

  /// Makes readable files of everything again.
  void turnOff(String secret, {Progress? onProgress}) {
    tidy();
    final file = place.readKey();
    if (file == null) throw const VaultException('The notes are not encrypted.');
    final data = file.unlock(sodium, secret);
    final keys = VaultKeys(sodium, data);
    data.dispose();
    try {
      if (file.isClearing) finishTurningOn(keys);
      final sealed = _sealed(keys);
      final notes = [
        ...sealed.list(const []).keys,
        for (final (path, _) in sealed.trash()) path,
        ...sealed.pictures(),
      ];
      if (sealed.damaged.isNotEmpty) {
        throw VaultException('${sealed.damaged.length} files in the folder Encrypted cannot be '
            'opened, so nothing was changed. Move them away first: '
            '${sealed.damaged.take(3).join(', ')}');
      }
      _fresh.createSync(recursive: true);
      final plain = PlainFiles(_fresh);
      for (final (i, path) in notes.indexed) {
        onProgress?.call(i, notes.length);
        _put(plain, path, sealed.read(path), _modified(sealed, path));
      }
      _copyDatabases(keys: keys, seal: false);
      insist(() => _fresh.renameSync(_ready.path));
    } finally {
      keys.dispose();
    }
    finishTurningOff();
  }

  /// Call before the vault is opened. Finishes or takes back what was cut off, so
  /// that no half of it stays on the disk.
  void tidy() {
    finishTurningOff();
    if (_fresh.existsSync()) insist(() => _fresh.deleteSync(recursive: true));
    if (place.newKey.existsSync() && !place.key.existsSync()) _dropSealed();
    if (place.readKey() != null) {
      // From a [turnOff] that was cut off, or not yet removed by [turnOn].
      _removeDatabase(place.index);
      _removeDatabase(place.book);
    }
  }

  /// Does the rest of [turnOff], if there is any. Needs no key.
  void finishTurningOff() {
    if (!_ready.existsSync()) return;
    final from = PlainFiles(_ready), to = PlainFiles(_root);
    for (final path in _plainNotes(from)) {
      _put(to, path, from.read(path), _modified(from, path));
      from.remove(path);
    }
    _dropSealedFiles();
    _removeDatabase(VaultPlace.sealed(place.index));
    if (place.book case final book?) _removeDatabase(VaultPlace.sealed(book));
    for (final file in [place.key, if (place.keyCopy case final copy?) File(copy)]) {
      if (file.existsSync()) insist(file.deleteSync);
    }
    // Only empty folders are left in it.
    insist(() => _ready.deleteSync(recursive: true));
  }

  // ------------------------------------------------------------- passphrase

  /// Locks the key with another passphrase. The old one and the old recovery key
  /// stop working. Returns the new recovery key.
  String change(String secret, String passphrase) {
    final file = place.readKey();
    if (file == null) throw const VaultException('The notes are not encrypted.');
    final data = file.unlock(sodium, secret);
    try {
      final (next, recovery) = KeyFile.lock(sodium, data, passphrase);
      place.writeKey(next.clearing(file.isClearing));
      if (KeyFile.read(place.key)?.unlock(sodium, passphrase) != data) {
        place.writeKey(file);
        throw const VaultException('The disk did not keep the key as it was written.');
      }
      return recovery;
    } finally {
      data.dispose();
    }
  }
}
