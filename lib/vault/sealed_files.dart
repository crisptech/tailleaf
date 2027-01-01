import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sodium/sodium_sumo.dart';

import 'key_file.dart';
import 'note_file.dart';
import 'note_files.dart';
import 'picture_name.dart';

/// An encrypted file that was changed, cut off, or made with another key.
class DamagedFile extends FileSystemException {
  const DamagedFile(String path) : super('The encrypted file is damaged', path);
}

/// One encrypted file for each note, in the folder `Encrypted`.
///
/// Its name is made from the path of the note with a secret key, so it says
/// nothing, but the same path always leads to the same file. Inside are the path
/// and the text:
///
///     TLF1 | 24 random bytes | encrypted: kind, [from], length, path, text
///
/// The name of the file is part of what is checked, so that files cannot be
/// swapped without anyone noticing. Pictures are kept the same way, in a folder of
/// their own.
class SealedFiles implements NoteFiles {
  SealedFiles(this.root, this._folder, this._keys);

  @override
  final Directory root;
  final Directory _folder;
  final VaultKeys _keys;

  static const extension = '.tailleaf';
  static final _magic = ascii.encode('TLF1');
  static const _nonce = 24;

  Aead get _aead => _keys.sodium.crypto.aeadXChaCha20Poly1305IETF;

  /// Files that could not be opened, by name.
  final damaged = <String>{};

  final _names = <String, String>{};
  final _paths = <String, String>{};

  /// Names that differ only in capitals are one note, as on Windows.
  String _name(String path) {
    final place = path.toLowerCase();
    return _names[place] ??= [
      for (final byte in _keys.sodium.crypto.genericHash(
        message: utf8.encode(place),
        key: _keys.names,
        outLen: 16,
      ))
        byte.toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  static bool _isTrash(String path) => path.startsWith('${NoteFiles.trashFolder}/');

  File _at(String name, {required bool trash}) => File(p.joinAll(
      [_folder.path, if (trash) NoteFiles.trashFolder, '$name$extension']));

  Directory get _pictures => Directory(p.join(_folder.path, PictureName.folder));

  File _file(String path) => PictureName.parse(path) != null
      ? File(p.join(_pictures.path, '${_name(path)}$extension'))
      : _at(_name(path), trash: _isTrash(path));

  // ------------------------------------------------------------ one file

  /// [from] is the file that this one replaces, for the case that the app is
  /// stopped before that is removed.
  Uint8List _seal(String path, List<int> bytes, {Uint8List? from}) {
    final name = utf8.encode(path);
    final plain = BytesBuilder(copy: false)
      ..addByte(from == null ? 0 : 1)
      ..add(from ?? const [])
      ..add((ByteData(4)..setUint32(0, name.length)).buffer.asUint8List())
      ..add(name)
      ..add(bytes);
    final nonce = _keys.sodium.randombytes.buf(_nonce);
    final locked = _aead.encrypt(
      message: plain.takeBytes(),
      nonce: nonce,
      key: _keys.notes,
      additionalData: utf8.encode('TLF1 ${_name(path)}'),
    );
    return Uint8List.fromList([..._magic, ...nonce, ...locked]);
  }

  ({String path, Uint8List bytes, Uint8List? from}) _unseal(File file) {
    final all = file.readAsBytesSync();
    final name = p.basenameWithoutExtension(file.path);
    try {
      if (all.length < _magic.length + _nonce + _aead.aBytes) throw DamagedFile(file.path);
      for (var i = 0; i < _magic.length; i++) {
        if (all[i] != _magic[i]) throw DamagedFile(file.path);
      }
      final plain = _aead.decrypt(
        cipherText: Uint8List.sublistView(all, _magic.length + _nonce),
        nonce: Uint8List.sublistView(all, _magic.length, _magic.length + _nonce),
        key: _keys.notes,
        additionalData: utf8.encode('TLF1 $name'),
      );
      final start = plain[0] == 0 ? 1 : 1 + _tag;
      final length = ByteData.sublistView(plain).getUint32(start);
      damaged.remove(name);
      return (
        path: utf8.decode(Uint8List.sublistView(plain, start + 4, start + 4 + length)),
        bytes: Uint8List.fromList(Uint8List.sublistView(plain, start + 4 + length)),
        from: plain[0] == 0 ? null : Uint8List.sublistView(plain, 1, start),
      );
    } on SodiumException {
      damaged.add(name);
      throw DamagedFile(file.path);
    } on DamagedFile {
      damaged.add(name);
      rethrow;
    }
  }

  /// One version of one file: where it is, its name, and its random bytes, which
  /// no other version has.
  static const _tag = 1 + 32 + _nonce;

  Uint8List _tagOf(String path) {
    final handle = _file(path).openSync();
    try {
      final head = handle.readSync(_magic.length + _nonce);
      return Uint8List.fromList([
        _isTrash(path) ? 1 : 0,
        ...ascii.encode(_name(path)),
        ...Uint8List.sublistView(head, _magic.length),
      ]);
    } finally {
      handle.closeSync();
    }
  }

  /// Removes the file that [tag] means, if it is still that version.
  void _finishMove(Uint8List tag) {
    final old = _at(ascii.decode(Uint8List.sublistView(tag, 1, 33)), trash: tag[0] == 1);
    if (!old.existsSync()) return;
    final handle = old.openSync();
    final Uint8List head;
    try {
      head = handle.readSync(_magic.length + _nonce);
    } finally {
      handle.closeSync();
    }
    if (head.length < _magic.length + _nonce) return;
    for (var i = 0; i < _nonce; i++) {
      if (head[_magic.length + i] != tag[33 + i]) return;
    }
    insist(old.deleteSync);
  }

  // ----------------------------------------------------------- all files

  List<File> _all({bool trash = false}) {
    final folder = trash ? Directory(p.join(_folder.path, NoteFiles.trashFolder)) : _folder;
    return trash && !folder.existsSync() ? const [] : _in(folder);
  }

  static List<File> _in(Directory folder) {
    return [
      for (final entry in folder.listSync(followLinks: false))
        if (entry is File && p.extension(entry.path) == extension) entry,
    ];
  }

  @override
  Map<String, Stamp> list(Iterable<String> known) {
    // A folder that is not there must not look like deleted notes.
    if (!_folder.existsSync()) {
      throw FileSystemException('The encrypted notes cannot be found', _folder.path);
    }
    for (final path in known) {
      _paths[_name(path)] = path;
    }
    final files = _all();
    for (final file in files) {
      final name = p.basenameWithoutExtension(file.path);
      if (_paths.containsKey(name) || file.lengthSync() == 0) continue;
      try {
        final note = _unseal(file);
        _paths[name] = note.path;
        if (note.from case final from?) _finishMove(from);
      } on FileSystemException {
        // Damaged files stay where they are and are counted.
      }
    }
    final found = <String, Stamp>{};
    for (final file in files) {
      final path = _paths[p.basenameWithoutExtension(file.path)];
      final stat = file.statSync();
      if (path == null || stat.size <= 0) continue;
      found[path] = (size: stat.size, modified: stat.modified.millisecondsSinceEpoch);
    }
    return found;
  }

  @override
  List<(String, DateTime)> trash() {
    final found = <(String, DateTime)>[];
    for (final file in _all(trash: true)) {
      try {
        found.add((_unseal(file).path, file.statSync().modified));
      } on FileSystemException {
        // Counted as damaged.
      }
    }
    return found;
  }

  @override
  List<String> pictures() {
    if (!_pictures.existsSync()) return const [];
    final found = <String>[];
    for (final file in _in(_pictures)) {
      try {
        found.add(_unseal(file).path);
      } on FileSystemException {
        // Counted as damaged.
      }
    }
    return found;
  }

  @override
  bool exists(String path) => _file(path).statSync().size > 0;

  @override
  Stamp? stamp(String path) {
    final stat = _file(path).statSync();
    return stat.size > 0
        ? (size: stat.size, modified: stat.modified.millisecondsSinceEpoch)
        : null;
  }

  @override
  Uint8List read(String path) => _unseal(_file(path)).bytes;

  void _write(String path, List<int> bytes, {Uint8List? from}) {
    final file = _file(path);
    file.parent.createSync(recursive: true);
    writeAtomically(file, _seal(path, bytes, from: from));
    _paths[_name(path)] = path;
  }

  @override
  void write(String path, List<int> bytes) => _write(path, bytes);

  @override
  bool claim(String path) {
    final file = _file(path);
    file.parent.createSync(recursive: true);
    try {
      file.createSync(exclusive: true);
    } on FileSystemException {
      if (!file.existsSync()) rethrow;
      // An empty one is from a claim that was cut off, and holds nothing.
      if (file.lengthSync() > 0) return false;
    }
    _write(path, const []);
    return true;
  }

  @override
  void move(String from, String to) {
    final old = _file(from), next = _file(to);
    final modified = old.statSync().modified;
    if (old.path == next.path) {
      _write(to, read(from));
    } else {
      _write(to, read(from), from: _tagOf(from));
      try {
        insist(old.deleteSync);
      } on FileSystemException {
        // Two of them would be two notes.
        next.deleteSync();
        rethrow;
      }
    }
    try {
      next.setLastModifiedSync(modified);
    } on FileSystemException {
      // Only the order in the list.
    }
  }

  @override
  void remove(String path) {
    final old = _file(path);
    if (old.existsSync()) insist(old.deleteSync);
  }

  @override
  void setModified(String path, DateTime time) => _file(path).setLastModifiedSync(time);
}
