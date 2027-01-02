import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../vault/note_index.dart' show openDatabase, scrubDatabase;
import 'version.dart';

/// Another device that this one exchanges notes with.
class Device {
  const Device({
    required this.id,
    required this.name,
    required this.mobile,
    required this.key,
    required this.address,
    required this.port,
    this.seen,
  });

  final String id;
  final String name;
  final bool mobile;

  /// Known to these two devices only. Each connection must prove it.
  final Uint8List key;

  /// Its Tailscale address, which stays the same.
  final String address;
  final int port;
  final DateTime? seen;

  Device change({String? name, String? address, int? port, DateTime? seen}) => Device(
        id: id,
        name: name ?? this.name,
        mobile: mobile,
        key: key,
        address: address ?? this.address,
        port: port ?? this.port,
        seen: seen ?? this.seen,
      );
}

typedef Base = ({NoteVersion version, Uint8List bytes});

/// Tests put a predictable one here, to repeat what went wrong.
Random idSource = Random.secure();

String randomId() {
  return [for (var i = 0; i < 8; i++) idSource.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
}

/// What sync remembers: the paired devices, the version of every note, and the
/// text that two devices last had in common.
///
/// Losing it loses no note. The devices then have to be paired again, and notes
/// that differ are joined without knowing what is older.
class SyncBook {
  SyncBook._(this._db, this.me);

  /// With [key] the file is encrypted.
  factory SyncBook.open(File file, {String? key}) {
    file.parent.createSync(recursive: true);
    try {
      return _prepare(openDatabase(file, key));
    } on SqliteException {
      for (final suffix in ['', '-wal', '-shm']) {
        final old = File('${file.path}$suffix');
        if (old.existsSync()) old.renameSync('${file.path}.damaged$suffix');
      }
      return _prepare(openDatabase(file, key));
    }
  }

  /// Takes over everything from [other], for a book that is still empty.
  void copyFrom(SyncBook other) => transaction(() {
        for (final table in ['me', 'devices', 'notes', 'bases', 'dated', 'resting']) {
          _db.execute('DELETE FROM $table');
          final rows = other._db.select('SELECT * FROM $table');
          if (rows.isEmpty) continue;
          final put = _db.prepare(
              'INSERT INTO $table VALUES (${List.filled(rows.columnNames.length, '?').join(', ')})');
          for (final row in rows) {
            put.execute(row.values);
          }
          put.close();
          final copied = _db.select('SELECT count(*) AS n FROM $table').first['n'];
          if (copied != rows.length) throw StateError('The sync book was not copied');
        }
      });

  static SyncBook _prepare(Database db) {
    try {
      // Written before anything is sent, so a crash cannot reuse a count.
      db.execute('''
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        CREATE TABLE IF NOT EXISTS me (id TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS devices (
          id TEXT PRIMARY KEY, name TEXT NOT NULL, mobile INTEGER NOT NULL, key BLOB NOT NULL,
          address TEXT NOT NULL, port INTEGER NOT NULL, seen INTEGER
        );
        CREATE TABLE IF NOT EXISTS notes (
          id TEXT PRIMARY KEY, path TEXT NOT NULL, place TEXT, hash TEXT NOT NULL,
          clock TEXT NOT NULL, modified INTEGER NOT NULL
        );
        CREATE UNIQUE INDEX IF NOT EXISTS notes_place ON notes (place);
        CREATE TABLE IF NOT EXISTS bases (
          note TEXT NOT NULL, device TEXT NOT NULL, sure INTEGER NOT NULL, path TEXT NOT NULL,
          hash TEXT NOT NULL, clock TEXT NOT NULL, bytes BLOB NOT NULL,
          PRIMARY KEY (note, device, sure)
        );
        CREATE TABLE IF NOT EXISTS dated (device TEXT PRIMARY KEY);
        CREATE TABLE IF NOT EXISTS resting (device TEXT PRIMARY KEY);
      ''');
      final rows = db.select('SELECT id FROM me');
      final me = rows.isEmpty ? randomId() : rows.first['id'] as String;
      if (rows.isEmpty) db.execute('INSERT INTO me VALUES (?)', [me]);
      return SyncBook._(db, me);
    } on SqliteException {
      db.close();
      rethrow;
    }
  }

  final Database _db;

  /// This device.
  final String me;

  late final _byId = _db.prepare('SELECT * FROM notes WHERE id = ?', persistent: true);
  late final _byPlace = _db.prepare('SELECT * FROM notes WHERE place = ?', persistent: true);
  late final _put = _db.prepare('''
    INSERT INTO notes VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT (id) DO UPDATE SET
      path = excluded.path, place = excluded.place, hash = excluded.hash,
      clock = excluded.clock, modified = excluded.modified
  ''', persistent: true);
  late final _putBase = _db.prepare('INSERT OR REPLACE INTO bases VALUES (?, ?, ?, ?, ?, ?, ?)',
      persistent: true);

  void close() {
    for (final statement in [_byId, _byPlace, _put, _putBase]) {
      statement.close();
    }
    _db.close();
  }

  T transaction<T>(T Function() work) {
    _db.execute('BEGIN');
    try {
      final result = work();
      _db.execute('COMMIT');
      return result;
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  // ------------------------------------------------------------------- notes

  static NoteVersion _version(Row row) => NoteVersion(
        id: row['id'] as String,
        path: row['path'] as String,
        hash: row['hash'] as String,
        clock: Clock.parse(row['clock'] as String),
        modified: row['modified'] as int,
      );

  /// Two names that differ only in capitals are one place.
  static String _place(String path) => path.toLowerCase();

  NoteVersion? note(String id) => _byId.select([id]).map(_version).firstOrNull;

  /// The note at [path], if it is not deleted.
  NoteVersion? at(String path) => _byPlace.select([_place(path)]).map(_version).firstOrNull;

  void put(NoteVersion v) => _put.execute([
        v.id,
        v.path,
        v.deleted ? null : _place(v.path),
        v.hash,
        v.clock.toString(),
        v.modified,
      ]);

  /// Every note ever, the deleted ones too, by id.
  List<NoteVersion> all() => [
        for (final row in _db.select('SELECT * FROM notes ORDER BY id')) _version(row),
      ];

  /// Nothing that was removed can be found in the file after this.
  void scrub() => scrubDatabase(_db);

  void forgetNotes() => _db.execute('DELETE FROM notes; DELETE FROM bases;');

  // ------------------------------------------------------------------- bases

  Base? base(String note, String device, {required bool sure}) {
    final rows = _db.select(
        'SELECT * FROM bases WHERE note = ? AND device = ? AND sure = ?', [note, device, sure ? 1 : 0]);
    if (rows.isEmpty) return null;
    final row = rows.first;
    return (
      version: NoteVersion(
        id: note,
        path: row['path'] as String,
        hash: row['hash'] as String,
        clock: Clock.parse(row['clock'] as String),
        modified: 0,
      ),
      bytes: Uint8List.fromList(zlib.decode(row['bytes'] as Uint8List)),
    );
  }

  void putBase(NoteVersion v, String device, List<int> bytes, {required bool sure}) =>
      _putBase.execute([
        v.id,
        device,
        sure ? 1 : 0,
        v.path,
        v.hash,
        v.clock.toString(),
        Uint8List.fromList(zlib.encode(bytes)),
      ]);

  /// The hash of the text in common, without unpacking the text.
  String? baseHash(String note, String device) => _db.select(
        'SELECT hash FROM bases WHERE note = ? AND device = ? AND sure = 1',
        [note, device],
      ).map((row) => row['hash'] as String).firstOrNull;

  /// Notes that were sent without an answer so far.
  List<String> unsure(String device) => [
        for (final row in _db.select('SELECT note FROM bases WHERE device = ? AND sure = 0', [device]))
          row['note'] as String,
      ];

  /// The device has what was sent to it.
  void confirmBase(String note, String device) => _db.execute(
      'UPDATE OR REPLACE bases SET sure = 1 WHERE note = ? AND device = ? AND sure = 0',
      [note, device]);

  void removeBases(String note) => _db.execute('DELETE FROM bases WHERE note = ?', [note]);

  // Versions before 0.6.0 gave notes the time of pairing as their date. Two devices
  // compare the dates once to put that right.

  bool isDated(String device) =>
      _db.select('SELECT 1 FROM dated WHERE device = ?', [device]).isNotEmpty;

  void setDated(String device) => _db.execute('INSERT OR IGNORE INTO dated VALUES (?)', [device]);

  void forgetDates() => _db.execute('DELETE FROM dated');

  // ----------------------------------------------------------------- devices

  List<Device> devices() => [
        for (final row in _db.select('SELECT * FROM devices ORDER BY name, id'))
          Device(
            id: row['id'] as String,
            name: row['name'] as String,
            mobile: row['mobile'] == 1,
            key: row['key'] as Uint8List,
            address: row['address'] as String,
            port: row['port'] as int,
            seen: row['seen'] == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(row['seen'] as int),
          ),
      ];

  Device? device(String id) => devices().where((d) => d.id == id).firstOrNull;

  void putDevice(Device d) => _db.execute(
        'INSERT OR REPLACE INTO devices VALUES (?, ?, ?, ?, ?, ?, ?)',
        [d.id, d.name, d.mobile ? 1 : 0, d.key, d.address, d.port, d.seen?.millisecondsSinceEpoch],
      );

  void removeDevice(String id) => _db
    ..execute('DELETE FROM devices WHERE id = ?', [id])
    ..execute('DELETE FROM bases WHERE device = ?', [id])
    ..execute('DELETE FROM dated WHERE device = ?', [id])
    ..execute('DELETE FROM resting WHERE device = ?', [id]);

  /// Phones that stay connected while their app is closed, so they may be called.
  Set<String> resting() =>
      {for (final row in _db.select('SELECT device FROM resting')) row['device'] as String};

  void setResting(String device, bool rests) => _db.execute(
      rests
          ? 'INSERT OR IGNORE INTO resting VALUES (?)'
          : 'DELETE FROM resting WHERE device = ?',
      [device]);
}
