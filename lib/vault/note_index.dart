import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'note_file.dart';
import 'picture_name.dart';

/// One row of the note list.
class NoteSummary {
  const NoteSummary({
    required this.path,
    required this.title,
    required this.snippet,
    required this.modified,
    this.found = const {},
  });

  /// Relative to the vault, with forward slashes on every platform.
  final String path;
  final String title;
  final String snippet;
  final DateTime modified;

  /// The words a search found, the way they are written in this note.
  final Set<String> found;

  /// Where the [found] words are in [text].
  Iterable<RegExpMatch> foundIn(String text) =>
      found.isEmpty ? const [] : _word.allMatches(text).where((m) => found.contains(m[0]));
}

final _word = RegExp(r'[\p{L}\p{N}\p{M}\p{Co}]+', unicode: true);

/// A deleted note that is still in the trash folder.
class TrashedNote {
  const TrashedNote({
    required this.path,
    required this.from,
    required this.title,
    required this.snippet,
    required this.deleted,
  });

  /// Where it is now, and where it was.
  final String path;
  final String from;
  final String title;
  final String snippet;

  /// When it was deleted, or last changed if that is not known.
  final DateTime deleted;
}

/// Opens [file], which is encrypted if there is a [key] of 64 hexadecimal digits.
///
/// With the wrong key, the first use of it throws a [SqliteException].
Database openDatabase(File file, String? key) {
  final db = sqlite3.open(file.path);
  if (key != null) db.execute('PRAGMA cipher = \'chacha20\'; PRAGMA key = "x\'$key\'";');
  return db;
}

/// Writes [db] anew, so that nothing is left in it of what was removed.
void scrubDatabase(Database db) => db.execute('VACUUM; PRAGMA wal_checkpoint(TRUNCATE);');

/// A copy of the notes' text that makes listing and searching fast.
///
/// It is never the only copy of anything: deleting the file only costs the time
/// to read the notes again.
class NoteIndex {
  NoteIndex._(this._db);

  /// Opens the index, starting over if the file is damaged or from another
  /// version.
  ///
  /// With [key] the file is encrypted.
  factory NoteIndex.open(File file, {String? key}) {
    file.parent.createSync(recursive: true);
    try {
      return NoteIndex._(_prepare(openDatabase(file, key)));
    } on SqliteException {
      for (final suffix in ['', '-wal', '-shm']) {
        final old = File('${file.path}$suffix');
        if (old.existsSync()) old.deleteSync();
      }
      return NoteIndex._(_prepare(openDatabase(file, key)));
    }
  }

  /// The same as [_withBars], with excerpts that show tables without their `|`.
  static const _version = 5;

  /// 0.8.0. The same as [_withoutPictures], with the table of pictures.
  static const _withBars = 4;

  /// 0.7.0 and before. They start over with any other version, so after them the
  /// pictures have to be looked up again.
  static const _withoutPictures = 3;

  final Database _db;

  late final _put = _db.prepare(
    'INSERT INTO notes (path, title, snippet, modified, size, hash) VALUES (?, ?, ?, ?, ?, ?) '
    'ON CONFLICT (path) DO UPDATE SET title = excluded.title, snippet = excluded.snippet, '
    'modified = excluded.modified, size = excluded.size, hash = excluded.hash RETURNING id',
    persistent: true,
  );
  late final _clearText = _db.prepare('DELETE FROM text WHERE rowid = ?', persistent: true);
  late final _clearPictures =
      _db.prepare('DELETE FROM pictures WHERE note = ?', persistent: true);
  late final _putText =
      _db.prepare('INSERT INTO text (rowid, title, body) VALUES (?, ?, ?)', persistent: true);

  late final _hash = _db.prepare('SELECT hash FROM notes WHERE path = ?', persistent: true);
  late final _has =
      _db.prepare('SELECT 1 FROM notes WHERE path = ? COLLATE NOCASE LIMIT 1', persistent: true);

  static Database _prepare(Database db) {
    try {
      db.execute('PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;');
      if (!const [_version, _withBars, _withoutPictures].contains(db.userVersion)) {
        db.execute('''
          DROP TABLE IF EXISTS notes;
          DROP TABLE IF EXISTS text;
          CREATE TABLE notes (
            id INTEGER PRIMARY KEY,
            path TEXT NOT NULL UNIQUE,
            title TEXT NOT NULL,
            snippet TEXT NOT NULL,
            modified INTEGER NOT NULL,
            size INTEGER NOT NULL,
            hash TEXT NOT NULL
          );
          CREATE INDEX notes_name ON notes (path COLLATE NOCASE);
          CREATE INDEX notes_modified ON notes (modified DESC);
          CREATE VIRTUAL TABLE text USING fts5 (
            title, body, tokenize = "unicode61 remove_diacritics 2", prefix = '1 2 3'
          );
          PRAGMA user_version = $_withoutPictures;
        ''');
      }
      // Not cleared with the rest: only this knows where a deleted note was.
      db.execute('CREATE TABLE IF NOT EXISTS trash '
          '(path TEXT PRIMARY KEY, origin TEXT NOT NULL, at INTEGER NOT NULL)');
      db.execute('CREATE TABLE IF NOT EXISTS memo (name TEXT PRIMARY KEY, value TEXT)');
      _preparePictures(db);
      _prepareExcerpts(db);
      return db;
    } on SqliteException {
      db.close();
      rethrow;
    }
  }

  /// Which note shows which picture.
  static void _preparePictures(Database db) {
    if (db.userVersion != _withoutPictures) return;
    db.execute('BEGIN');
    try {
      db.execute('DROP TABLE IF EXISTS pictures');
      db.execute('CREATE TABLE pictures (note INTEGER NOT NULL, name TEXT NOT NULL)');
      db.execute('CREATE INDEX pictures_note ON pictures (note)');
      // A newer device may have sent notes with pictures.
      for (final row in db.select(
          "SELECT rowid, body FROM text WHERE body LIKE '%${PictureName.folder}/%'")) {
        for (final name in PictureName.all(row['body'] as String)) {
          db.execute('INSERT INTO pictures VALUES (?, ?)', [row['rowid'], name]);
        }
      }
      db.execute('PRAGMA user_version = $_withBars');
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// Writes the excerpts with a `|` again, from the text that is here already.
  static void _prepareExcerpts(Database db) {
    if (db.userVersion == _version) return;
    db.execute('BEGIN');
    try {
      for (final row in db.select('SELECT n.id, n.path, t.body FROM notes n '
          "JOIN text t ON t.rowid = n.id WHERE n.snippet LIKE '%|%' OR n.title LIKE '%|%'")) {
        final (:title, :snippet) = describe(
            row['body'] as String, p.posix.basenameWithoutExtension(row['path'] as String));
        db.execute('UPDATE notes SET title = ?, snippet = ? WHERE id = ?',
            [title, snippet, row['id']]);
      }
      db.execute('PRAGMA user_version = $_version');
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// Every picture that notes show, or only those of the note at [path].
  Set<String> pictures([String? path]) => {
        for (final row in path == null
            ? _db.select('SELECT DISTINCT name FROM pictures')
            : _db.select(
                'SELECT name FROM pictures WHERE note = (SELECT id FROM notes WHERE path = ?)',
                [path]))
          row['name'] as String,
      };

  /// Whether any note shows the picture called [name].
  bool shows(PictureName name) =>
      _db.select('SELECT 1 FROM pictures WHERE name = ? LIMIT 1', [name.path]).isNotEmpty;

  /// Nothing that was removed can be found in the file after this.
  void scrub() {
    _db.execute("INSERT INTO text (text) VALUES ('optimize')");
    scrubDatabase(_db);
  }

  /// Statements go first: one left open would keep the file locked.
  void close() {
    _put.close();
    _clearText.close();
    _clearPictures.close();
    _putText.close();
    _hash.close();
    _has.close();
    _db.close();
  }

  void trashed(String path, String from, DateTime at) => _db.execute(
      'INSERT OR REPLACE INTO trash VALUES (?, ?, ?)', [path, from, at.millisecondsSinceEpoch]);

  void untrashed(String path) => _db.execute('DELETE FROM trash WHERE path = ?', [path]);

  /// Where each deleted note was, and when it was deleted.
  Map<String, (String, DateTime)> trash() => {
        for (final row in _db.select('SELECT path, origin, at FROM trash'))
          row['path'] as String: (
            row['origin'] as String,
            DateTime.fromMillisecondsSinceEpoch(row['at'] as int),
          ),
      };

  /// Something to remember that only matters while the index exists.
  String? memo(String name) => _db
      .select('SELECT value FROM memo WHERE name = ?', [name])
      .map((row) => row['value'] as String?)
      .firstOrNull;

  void setMemo(String name, String? value) =>
      _db.execute('INSERT OR REPLACE INTO memo VALUES (?, ?)', [name, value]);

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

  /// Size and time of every known file, to find the ones that changed.
  Map<String, ({int size, int modified})> stamps() => {
        for (final row in _db.select('SELECT path, size, modified FROM notes'))
          row['path'] as String: (
            size: row['size'] as int,
            modified: row['modified'] as int,
          ),
      };

  Map<String, String> hashes() => {
        for (final row in _db.select('SELECT path, hash FROM notes'))
          row['path'] as String: row['hash'] as String,
      };

  String? hashOf(String path) {
    final rows = _hash.select([path]);
    return rows.isEmpty ? null : rows.first['hash'] as String;
  }

  /// When the note was last changed, in milliseconds since 1970.
  int? modifiedOf(String path) => _db
      .select('SELECT modified FROM notes WHERE path = ?', [path])
      .map((row) => row['modified'] as int)
      .firstOrNull;

  void setModified(String path, int modified) =>
      _db.execute('UPDATE notes SET modified = ? WHERE path = ?', [modified, path]);

  /// Whatever the capitals.
  bool has(String path) => _has.select([path]).isNotEmpty;

  void put({
    required String path,
    required String title,
    required String snippet,
    required int modified,
    required int size,
    required String hash,
    required String body,
  }) {
    final id = _put.select([path, title, snippet, modified, size, hash]).first['id'] as int;
    _clearText.execute([id]);
    _clearPictures.execute([id]);
    final pictures = PictureName.all(body);
    for (final name in pictures) {
      _db.execute('INSERT INTO pictures VALUES (?, ?)', [id, name]);
      // Nobody searches for the digits in it.
      body = body.replaceAll('($name)', '()');
    }
    _putText.execute([id, title, body]);
  }

  void remove(String path) {
    final rows = _db.select('DELETE FROM notes WHERE path = ? RETURNING id', [path]);
    for (final row in rows) {
      _clearText.execute([row['id']]);
      _clearPictures.execute([row['id']]);
    }
  }

  static NoteSummary _summary(Row row) => NoteSummary(
        path: row['path'] as String,
        title: row['title'] as String,
        snippet: row['snippet'] as String,
        modified: DateTime.fromMillisecondsSinceEpoch(row['modified'] as int),
      );

  /// Every note, the last changed first.
  List<NoteSummary> all() => [
        for (final row in _db.select(
            'SELECT path, title, snippet, modified FROM notes ORDER BY modified DESC, path'))
          _summary(row),
      ];

  /// How many notes [search] returns at most.
  static const mostFound = 200;

  /// Notes that hold every word of [query], best match first. The last letters
  /// of a word may be missing, so results appear while typing.
  List<NoteSummary> search(String query, {int limit = mostFound}) {
    final words = [
      for (final match in _word.allMatches(query)) '"${match[0]}"*',
    ];
    if (words.isEmpty) return const [];
    return [
      for (final row in _db.select(
        'SELECT n.path, n.title, n.modified, highlight(text, 0, char(1), char(2)) AS marked, '
        "snippet(text, 1, char(1), char(2), ' … ', 18) AS snippet "
        'FROM text JOIN notes n ON n.id = text.rowid '
        'WHERE text MATCH ? ORDER BY bm25(text, 8.0, 1.0), n.modified DESC LIMIT ?',
        [words.join(' '), limit],
      ))
        _result(row),
    ];
  }

  static final _spaces = RegExp(r'\s+');

  /// What the search puts around a word that it found.
  static final _marked = RegExp('\x01([^\x02]*)\x02');
  static final _marks = RegExp('[\x01\x02]');

  static NoteSummary _result(Row row) {
    final title = row['title'] as String, snippet = row['snippet'] as String;
    final found = {
      for (final text in [row['marked'] as String, snippet])
        for (final match in _marked.allMatches(text))
          for (final word in _word.allMatches(match[1]!)) word[0]!,
    };
    final lines = [
      for (final line in snippet.replaceAll(_marks, '').split('\n').map(plainLine))
        if (line.isNotEmpty) line,
    ];
    // It stands above the excerpt already.
    if (lines.length > 1 && lines.first == title) lines.removeAt(0);
    final note = NoteSummary(
      path: row['path'] as String,
      title: title,
      snippet: lines.fold('', joinLines).replaceAll(_spaces, ' ').trim(),
      modified: DateTime.fromMillisecondsSinceEpoch(row['modified'] as int),
      found: found,
    );
    // The row is short, so the word has to be near its start.
    final first = note.foundIn(note.snippet).firstOrNull?.start ?? 0;
    if (first <= 24) return note;
    final from =
        _word.allMatches(note.snippet).firstWhere((word) => word.start >= first - 16).start;
    return NoteSummary(
      path: note.path,
      title: title,
      snippet: '\u2026 ${note.snippet.substring(from)}',
      modified: note.modified,
      found: found,
    );
  }
}
