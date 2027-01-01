import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sodium/sodium_sumo.dart';
import 'package:sqlite3/sqlite3.dart';

import '../vault/boxes.dart';
import '../vault/key_file.dart';
import '../vault/note_file.dart';
import '../vault/note_index.dart' show openDatabase;
import '../vault/picture_name.dart';
import '../vault/vault.dart';
import 'replica.dart';
import 'sync_book.dart';
import 'version.dart';

/// What is written on the outside of a letter: which note it is about, without saying
/// so, the device that wrote it, and a number that grows.
class LetterName {
  const LetterName(this.tag, this.device, this.number);

  final String tag;
  final String device;
  final int number;

  static final _form = RegExp(r'^([0-9a-f]{32})-([0-9a-f]{16})-([1-9][0-9]{0,15})$');

  /// Null if [text] is anything else, so that a name can never lead out of a folder.
  static LetterName? parse(String text) {
    final match = _form.firstMatch(text);
    if (match == null) return null;
    final number = int.parse(match[3]!);
    return number > 1 << 52 ? null : LetterName(match[1]!, match[2]!, number);
  }

  /// A newer letter about the same note from the same device replaces this one.
  String get place => '$tag-$device';

  @override
  String toString() => '$place-$number';
}

/// The letters of all boxes on this device, which anyone may carry and only the owner
/// of a box can read.
///
/// For each note and each device only the newest is kept.
class LetterStore {
  LetterStore(Directory home) : boxes = Boxes(home);

  final Boxes boxes;

  late final SodiumSumo sodium = loadSodium();

  /// Of a picture, and a little more around it.
  static const largest = (16 << 20) + 4096;

  static final _magic = ascii.encode('TLL1');
  static const _nonce = 24, _signature = 64;

  Directory _folder(String box) => Directory(p.join(boxes.home.path, box, 'letters'));
  File _file(String box, LetterName name) => File(p.join(_folder(box).path, '$name'));

  /// By [LetterName.place].
  Map<String, LetterName> all(String box) {
    final folder = _folder(box);
    final found = <String, LetterName>{};
    if (!folder.existsSync()) return found;
    for (final entry in folder.listSync(followLinks: false)) {
      final name = entry is File ? LetterName.parse(p.basename(entry.path)) : null;
      if (name == null) continue;
      final other = found[name.place];
      if (other == null || other.number < name.number) found[name.place] = name;
    }
    return found;
  }

  bool has(String box, LetterName name) => Boxes.isId(box) && _file(box, name).existsSync();

  /// Whether the letter that a moved note went with is here, or a later one.
  bool hasMoved(String letter) {
    final [box, text, ...] = [...letter.split('/'), ''];
    final name = LetterName.parse(text);
    if (name == null || !Boxes.isId(box)) return false;
    return (all(box)[name.place]?.number ?? 0) >= name.number;
  }

  /// Null if it is gone, because a newer one came.
  Uint8List? read(String box, LetterName name) {
    try {
      return _file(box, name).readAsBytesSync();
    } on FileSystemException {
      return null;
    }
  }

  /// The same on two devices exactly if they have the same letters.
  String digest(String box) =>
      sha256.convert(utf8.encode(([for (final n in all(box).values) '$n']..sort()).join('\n')))
          .toString()
          .substring(0, 32);

  static Uint8List _about(String box, LetterName name) => utf8.encode('TLL1 $box $name');

  /// Keeps a letter from another device. False if it is not from the owner of the box,
  /// or damaged, or older than what is here.
  bool put(String box, LetterName name, Uint8List bytes) {
    final check = _checks[box] ??= switch (boxes.key(box)) {
      null => null,
      final key => Boxes.checkOf(sodium, box, key),
    };
    if (check == null || bytes.length > largest || !_isReal(box, name, bytes, check)) return false;
    return _keep(box, name, bytes);
  }

  final _checks = <String, Uint8List?>{};

  bool _isReal(String box, LetterName name, Uint8List bytes, Uint8List check) {
    if (bytes.length < _magic.length + _signature + _nonce) return false;
    for (var i = 0; i < _magic.length; i++) {
      if (bytes[i] != _magic[i]) return false;
    }
    final body = Uint8List.sublistView(bytes, _magic.length + _signature);
    return sodium.crypto.sign.verifyDetached(
      message: Uint8List.fromList([..._about(box, name), ...body]),
      signature:
          Uint8List.fromList(Uint8List.sublistView(bytes, _magic.length, _magic.length + _signature)),
      publicKey: check,
    );
  }

  bool _keep(String box, LetterName name, Uint8List bytes) {
    final older = all(box)[name.place];
    if (older != null && older.number >= name.number) return false;
    _folder(box).createSync(recursive: true);
    writeAtomically(_file(box, name), bytes);
    if (older != null) {
      // Another program may hold it. It is ignored from now on, and goes with the next.
      try {
        _file(box, older).deleteSync();
      } on FileSystemException {
        // See above.
      }
    }
    return true;
  }

  /// Keeps the key file of a box from another device, if it is real and newer.
  bool putKey(String box, Object? values) {
    final next = KeyFile.from(values);
    if (!Boxes.isId(box) || next == null) return false;
    if (Boxes.checkOf(sodium, box, next) == null || !Boxes.isNewer(next, boxes.key(box))) {
      return false;
    }
    next.write(boxes.keyFile(box));
    return true;
  }

  /// Writes a letter of this device and returns its name.
  LetterName write(String box, LetterKeys keys, LetterName name, Uint8List plain) {
    final nonce = sodium.randombytes.buf(_nonce);
    final body = Uint8List.fromList([
      ...nonce,
      ...sodium.crypto.aeadXChaCha20Poly1305IETF.encrypt(
        message: plain,
        nonce: nonce,
        key: keys.content,
        additionalData: _about(box, name),
      ),
    ]);
    final signature = keys.sign(Uint8List.fromList([..._about(box, name), ...body]));
    _keep(box, name, Uint8List.fromList([..._magic, ...signature, ...body]));
    return name;
  }

  /// What is in a letter, or null if it cannot be opened.
  Uint8List? open(String box, LetterKeys keys, LetterName name) {
    final bytes = read(box, name);
    if (bytes == null || !_isReal(box, name, bytes, keys.check)) return null;
    final body = Uint8List.sublistView(bytes, _magic.length + _signature);
    try {
      return keys.sodium.crypto.aeadXChaCha20Poly1305IETF.decrypt(
        cipherText: Uint8List.sublistView(body, _nonce),
        nonce: Uint8List.sublistView(body, 0, _nonce),
        key: keys.content,
        additionalData: _about(box, name),
      );
    } on SodiumException {
      return null;
    }
  }
}

/// What an open box remembers about its letters. Encrypted like the rest of it.
///
/// Losing it loses nothing: the letters are then read again.
class _LetterBook {
  _LetterBook(File file, String key) {
    try {
      _db = _prepare(openDatabase(file, key));
    } on SqliteException {
      for (final suffix in ['', '-wal', '-shm']) {
        final old = File('${file.path}$suffix');
        if (old.existsSync()) old.deleteSync();
      }
      _db = _prepare(openDatabase(file, key));
    }
  }

  static Database _prepare(Database db) {
    try {
      db.execute('''
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        CREATE TABLE IF NOT EXISTS letters (
          place TEXT PRIMARY KEY, number INTEGER NOT NULL, note TEXT NOT NULL,
          clock TEXT NOT NULL, open INTEGER
        );
        CREATE TABLE IF NOT EXISTS past (
          id INTEGER PRIMARY KEY, note TEXT NOT NULL, path TEXT NOT NULL, hash TEXT NOT NULL,
          clock TEXT NOT NULL, bytes BLOB NOT NULL
        );
        CREATE INDEX IF NOT EXISTS past_note ON past (note);
      ''');
      return db;
    } on SqliteException {
      db.close();
      rethrow;
    }
  }

  late final Database _db;

  void close() => _db.close();

  /// For each place the newest letter that was read, and since when it waits for
  /// another device to join what both changed.
  Map<String, ({int number, String note, String clock, int? open})> read() => {
        for (final row in _db.select('SELECT * FROM letters'))
          row['place'] as String: (
            number: row['number'] as int,
            note: row['note'] as String,
            clock: row['clock'] as String,
            open: row['open'] as int?,
          ),
      };

  void mark(LetterName name, String note, String clock, {int? open}) => _db.execute(
      'INSERT OR REPLACE INTO letters VALUES (?, ?, ?, ?, ?)',
      [name.place, name.number, note, clock, open]);

  /// How many earlier versions of a note are kept at most.
  static const _mostPast = 24;

  void remember(NoteVersion v, Uint8List bytes) {
    final last = _db.select(
        'SELECT clock FROM past WHERE note = ? ORDER BY id DESC LIMIT 1', [v.id]).firstOrNull;
    if (last?['clock'] == v.clock.toString()) return;
    _db.execute('INSERT INTO past (note, path, hash, clock, bytes) VALUES (?, ?, ?, ?, ?)',
        [v.id, v.path, v.hash, v.clock.toString(), Uint8List.fromList(zlib.encode(bytes))]);
    final ids = [
      for (final row in _db.select('SELECT id FROM past WHERE note = ? ORDER BY id', [v.id]))
        row['id'] as int,
    ];
    if (ids.length <= _mostPast) return;
    // Fewer, the older they are. An older common text only means more to compare.
    for (var i = 1; i < ids.length ~/ 2; i += 2) {
      _db.execute('DELETE FROM past WHERE id = ?', [ids[i]]);
    }
  }

  void forget(String note) => _db.execute('DELETE FROM past WHERE note = ?', [note]);

  /// The newest version of [note] that both [a] and [b] came from.
  ({NoteVersion version, Uint8List bytes})? common(String note, Clock a, Clock b) {
    Row? best;
    var most = -1;
    for (final row in _db.select('SELECT * FROM past WHERE note = ?', [note])) {
      final clock = Clock.parse(row['clock'] as String);
      if (!a.covers(clock) || !b.covers(clock)) continue;
      final steps = clock.counts.values.fold(0, (a, b) => a + b);
      if (steps > most) (best, most) = (row, steps);
    }
    if (best == null) return null;
    return (
      version: NoteVersion(
        id: note,
        path: best['path'] as String,
        hash: best['hash'] as String,
        clock: Clock.parse(best['clock'] as String),
        modified: 0,
      ),
      bytes: Uint8List.fromList(zlib.decode(best['bytes'] as Uint8List)),
    );
  }
}

/// An open box: writes a letter for everything that changes in it, and reads those of
/// the other devices.
///
/// There is no connection to them. So every rule here has to work with letters that
/// come in any order, late, or never, while the others may not even be unlocked.
class Letters {
  Letters(
    this.vault,
    this.store,
    this.box,
    this.keys, {
    required this.name,
    required this.mobile,
    required this.onWritten,
    this.now = DateTime.now,
  }) {
    final place = store.boxes.place(box);
    sync = SyncBook.open(File(VaultPlace.sealed(place.book!)), key: vault.keys!.book);
    _book = _LetterBook(File(p.join(place.root, 'letters.sealed.db')), vault.keys!.book);
    replica = Replica(vault, sync, announce: _announce);
    _writeMissing();
  }

  final Vault vault;
  final LetterStore store;
  final String box;
  final LetterKeys keys;

  /// Of this device.
  final String name;
  final bool mobile;

  /// There are new letters for the other devices.
  final void Function() onWritten;
  final DateTime Function() now;

  late final SyncBook sync;
  late final _LetterBook _book;
  late final Replica replica;

  /// Changes made on two devices are joined by one of them, so that they do not join
  /// each other's results for ever. If that one does not come back, the other does it
  /// after this long.
  static const patience = Duration(minutes: 10);

  void close() {
    _book.close();
    sync.close();
    keys.dispose();
  }

  String _tag(String what) => [
        for (final byte in keys.sodium.crypto.genericHash(
          message: utf8.encode(what),
          key: keys.tags,
          outLen: 16,
        ))
          byte.toRadixString(16).padLeft(2, '0'),
      ].join();

  static Uint8List _pack(Map<String, Object?> head, List<int> bytes) {
    final text = utf8.encode(jsonEncode(head));
    return (BytesBuilder(copy: false)
          ..add((ByteData(4)..setUint32(0, text.length)).buffer.asUint8List())
          ..add(text)
          ..add(bytes))
        .takeBytes();
  }

  static (Map<String, Object?>, Uint8List) _unpack(Uint8List plain) {
    final length = ByteData.sublistView(plain).getUint32(0);
    return (
      jsonDecode(utf8.decode(Uint8List.sublistView(plain, 4, 4 + length))) as Map<String, Object?>,
      Uint8List.fromList(Uint8List.sublistView(plain, 4 + length)),
    );
  }

  // ----------------------------------------------------------------- writing

  /// The same as the replica has it, which also announces while it is being made.
  Uint8List? _bytesOf(NoteVersion version) {
    if (version.deleted || !vault.exists(version.path)) return null;
    final bytes = vault.read(version.path);
    return hashBytes(bytes) == version.hash ? bytes : null;
  }

  void _announce(NoteVersion version, String? from) {
    if (version.deleted) {
      _book.forget(version.id);
    } else if (_bytesOf(version) case final bytes?) {
      _book.remember(version, bytes);
    }
    // What came in a letter is in that letter.
    if (from == null) _write(version);
  }

  LetterName _next(String tag) {
    final last = store.all(box)['$tag-${sync.me}']?.number ?? 0;
    // Going by the clock, it also grows if the letters of this device were lost.
    final time = now().millisecondsSinceEpoch;
    return LetterName(tag, sync.me, time > last ? time : last + 1);
  }

  LetterName? _write(NoteVersion version) {
    final bytes = version.deleted ? Uint8List(0) : _bytesOf(version);
    // Changed just now. The next look finds that, and writes about it.
    if (bytes == null || bytes.length > Replica.largest) return null;
    if (!version.deleted) _writePictures(version.path);
    final letter = store.write(
      box,
      keys,
      _next(_tag(version.id)),
      _pack({'v': version.toJson(), 'name': name, 'mobile': mobile}, bytes),
    );
    _book.mark(letter, version.id, version.clock.toString());
    onWritten();
    return letter;
  }

  /// The pictures of a note go before it. One letter for each is enough, whoever wrote it.
  void _writePictures(String path) {
    final shown = vault.picturesOf(path);
    if (shown.isEmpty) return;
    final there = {for (final letter in store.all(box).values) letter.tag};
    for (final picture in shown) {
      final tag = _tag('picture ${picture.path}');
      if (there.contains(tag)) continue;
      final bytes = vault.pictures.read(picture);
      if (bytes == null) continue;
      final letter =
          store.write(box, keys, _next(tag), _pack({'picture': picture.path}, bytes));
      _book.mark(letter, '', '');
      onWritten();
    }
  }

  /// A letter for every note that has none the way it is now, for example because the
  /// app was stopped right after saving.
  void _writeMissing() {
    final there = store.all(box);
    final read = _book.read();
    final written = {
      for (final MapEntry(key: place, :value) in read.entries)
        if (there[place]?.number == value.number) '${value.note} ${value.clock}',
    };
    for (final v in sync.all()) {
      if (!written.contains('${v.id} ${v.clock}')) _write(v);
    }
  }

  /// Gives everything that was changed on this device a new version, and a letter.
  void scan() => replica.scan();

  // ----------------------------------------------------------------- reading

  /// Takes in what the letters say that were not read yet. Returns whether anything
  /// on the screen may have changed.
  bool read() {
    replica.scan();
    var any = false;
    // What a letter brought may settle one that had to wait, even an earlier one.
    while (_readOnce()) {
      any = true;
    }
    return any;
  }

  bool _readOnce() {
    // If the files were lost, every letter counts again.
    final done = sync.all().isEmpty
        ? const <String, ({int number, String note, String clock, int? open})>{}
        : _book.read();
    final time = now().millisecondsSinceEpoch;
    final waiting = <(LetterName, int?)>[
      for (final MapEntry(key: place, value: letter) in store.all(box).entries)
        if (done[place] case final old?) ...[
          if (letter.number > old.number) (letter, null) else if (old.open case final since?)
            (letter, since),
        ] else
          (letter, null),
    ];
    // The order in which they were written, which is the least work.
    waiting.sort((a, b) => a.$1.number.compareTo(b.$1.number));
    var any = false;
    for (final (letter, since) in waiting) {
      final plain = store.open(box, keys, letter);
      if (plain == null) continue;
      try {
        final (head, bytes) = _unpack(plain);
        if (head['picture'] case final String path) {
          final picture = PictureName.parse(path);
          if (picture != null && !vault.pictures.has(picture)) {
            any = vault.pictures.put(picture, bytes) || any;
          }
          _book.mark(letter, '', '');
          continue;
        }
        final version = NoteVersion.fromJson((head['v']! as List).cast<Object?>());
        final from = Device(
          id: letter.device,
          name: head['name']! as String,
          mobile: head['mobile'] == true,
          key: Uint8List(0),
          address: '',
          port: 0,
        );
        final old = sync.note(version.id);
        final late = since != null && (time - since).abs() >= patience.inMilliseconds;
        _take(version, version.deleted ? null : bytes, from, late: late);
        final now = sync.note(version.id);
        final isOpen = now == null || !now.clock.covers(version.clock);
        _book.mark(letter, version.id, version.clock.toString(), open: isOpen ? since ?? time : null);
        any = any || now?.clock != old?.clock;
      } on FileSystemException {
        // Held by another program. The next time it may work.
      } on FormatException {
        // From a later version, or a mistake. It stays where it is.
      } on TypeError {
        // The same.
      }
    }
    return any;
  }

  /// Computers join for phones, otherwise the ids decide, as between two devices that
  /// are connected.
  bool _joinsWith(Device other) => other.id == sync.me || (mobile == other.mobile
      ? sync.me.compareTo(other.id) < 0
      : !mobile);

  void _take(NoteVersion remote, Uint8List? bytes, Device from, {required bool late}) {
    final local = sync.note(remote.id);
    if (local != null && !local.clock.covers(remote.clock) && !remote.clock.covers(local.clock)) {
      final common = _book.common(remote.id, local.clock, remote.clock);
      // What the last joining left behind may be newer.
      final known = sync.base(remote.id, from.id, sure: true)?.version.clock;
      if (common != null && !(known?.covers(common.version.clock) ?? false)) {
        sync.putBase(common.version, from.id, common.bytes, sure: true);
      }
    }
    replica.receive(remote, bytes, from, joins: late || _joinsWith(from));
  }

  // ------------------------------------------------------------------ moving

  /// Takes in a note from outside. What was written is read back before this returns
  /// where it is, and only then may the other copy go.
  String moveIn(String path, Uint8List bytes, int modified, Map<String, Uint8List> files) {
    for (final MapEntry(:key, :value) in files.entries) {
      final picture = PictureName.parse(key);
      if (picture == null) continue;
      if (!vault.pictures.has(picture) && !vault.pictures.put(picture, value)) {
        throw const VaultException('A picture of this note is damaged, so it was not moved.');
      }
    }
    final target = vault.has(path) ? vault.freePath(path) : path;
    vault.put(target, bytes, DateTime.fromMillisecondsSinceEpoch(modified));
    replica.scan();
    final version = sync.at(target);
    final letter = version == null ? null : store.all(box)['${_tag(version.id)}-${sync.me}'];
    final kept = letter == null ? null : store.open(box, keys, letter);
    bool same(Uint8List a) => hashBytes(a) == hashBytes(bytes);
    if (kept == null || !same(_unpack(kept).$2) || !same(vault.read(target))) {
      throw const VaultException('The disk did not keep the note as it was written.');
    }
    return '$box/$letter';
  }
}
