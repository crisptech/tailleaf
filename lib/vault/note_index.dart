import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'note_file.dart';
import 'note_links.dart';
import 'picture_name.dart';

/// A tag without its `#`, and how many notes have it.
typedef NoteTag = ({String name, int notes});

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

  /// The same as [_withoutLinks], with the tables of links and tags, and excerpts that
  /// show links without their brackets.
  static const _version = 6;

  /// 0.9.0. The same as [_withBars], with excerpts that show tables without their `|`.
  static const _withoutLinks = 5;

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
  late final _mentions = _Mentions(_db);
  late final _putText =
      _db.prepare('INSERT INTO text (rowid, title, body) VALUES (?, ?, ?)', persistent: true);

  late final _hash = _db.prepare('SELECT hash FROM notes WHERE path = ?', persistent: true);
  late final _has =
      _db.prepare('SELECT 1 FROM notes WHERE path = ? COLLATE NOCASE LIMIT 1', persistent: true);

  static Database _prepare(Database db) {
    try {
      db.execute('PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;');
      if (!const [_version, _withoutLinks, _withBars, _withoutPictures].contains(db.userVersion)) {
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
      _prepareLinks(db);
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
    if (db.userVersion != _withBars) return;
    db.execute('BEGIN');
    try {
      for (final row in db.select('SELECT n.id, n.path, t.body FROM notes n '
          "JOIN text t ON t.rowid = n.id WHERE n.snippet LIKE '%|%' OR n.title LIKE '%|%'")) {
        _describeAgain(db, row);
      }
      db.execute('PRAGMA user_version = $_withoutLinks');
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  static void _describeAgain(Database db, Row row) {
    final (:title, :snippet) = describe(
        row['body'] as String, p.posix.basenameWithoutExtension(row['path'] as String));
    db.execute(
        'UPDATE notes SET title = ?, snippet = ? WHERE id = ?', [title, snippet, row['id']]);
  }

  /// Which note links where and has which tags, from the text that is here already.
  static void _prepareLinks(Database db) {
    if (db.userVersion != _withoutLinks) return;
    db.execute('BEGIN');
    try {
      // A link is there once for each of its [keysFor], which is nearly always one. `names`
      // has the [keysOf] the notes.
      db.execute('''
        DROP TABLE IF EXISTS links;
        DROP TABLE IF EXISTS names;
        DROP TABLE IF EXISTS tags;
        CREATE TABLE links (note INTEGER NOT NULL, name TEXT NOT NULL, key TEXT NOT NULL);
        CREATE TABLE names (note INTEGER NOT NULL, key TEXT NOT NULL);
        CREATE TABLE tags (note INTEGER NOT NULL, name TEXT NOT NULL, written TEXT NOT NULL);
      ''');
      for (final row in db.select('SELECT n.id, n.path, t.body FROM notes n '
          "JOIN text t ON t.rowid = n.id WHERE instr(n.snippet, '[[') OR instr(n.title, '[[')")) {
        _describeAgain(db, row);
      }
      final put = _Mentions(db);
      try {
        for (final row in db.select('SELECT id, path, title FROM notes')) {
          put.names(row['id'] as int, row['path'] as String, row['title'] as String);
        }
        for (final row in db.select('SELECT rowid, body FROM text '
            "WHERE instr(body, '#') OR instr(body, '[[') OR instr(body, '.md')")) {
          put.mentions(row['rowid'] as int, row['body'] as String);
        }
      } finally {
        put.close();
      }
      db.execute('''
        CREATE INDEX links_key ON links (key, name);
        CREATE INDEX links_name ON links (name, note);
        CREATE INDEX links_note ON links (note);
        CREATE INDEX names_key ON names (key, note);
        CREATE INDEX names_note ON names (note);
        CREATE INDEX tags_name ON tags (name, written, note);
        CREATE INDEX tags_note ON tags (note);
        PRAGMA user_version = $_version;
      ''');
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// The notes that link to the one at [path], the last changed first.
  List<NoteSummary> linkedFrom(String path) {
    final row = _db.select('SELECT title FROM notes WHERE path = ?', [path]).firstOrNull;
    if (row == null) return const [];
    final me = (path: path, title: row['title'] as String);
    final from = <String>{}, names = <String>[];
    for (final row in _in('SELECT DISTINCT name FROM links WHERE key IN', keysOf(me))) {
      final name = row['name'] as String;
      if (noteCalled(name, [me]) == null) continue;
      // Another note may be called the same.
      final notes = [
        for (final row in _in(
            'SELECT path, title FROM notes WHERE id IN (SELECT note FROM names WHERE key IN',
            keysFor(name),
            ')'))
          (path: row['path'] as String, title: row['title'] as String),
      ];
      final meant = noteCalled(name, notes)?.path;
      final linking = {
        for (final row in _db.select(
            'SELECT path FROM notes WHERE id IN (SELECT note FROM links WHERE name = ?)', [name]))
          row['path'] as String,
      };
      final before = from.length;
      if (meant == path) {
        from.addAll(linking);
      } else if (linking.contains(meant) &&
          noteCalled(name, notes, from: meant)?.path == path) {
        from.add(meant!);
      }
      if (from.length > before) names.add(name);
    }
    from.remove(path);
    if (from.isEmpty) return const [];
    return [
      for (final row in _in(
          'SELECT path, title, snippet, modified FROM notes '
              'WHERE id IN (SELECT note FROM links WHERE name IN',
          names,
          ') ORDER BY modified DESC, path'))
        if (from.contains(row['path'])) _summary(row),
    ];
  }

  ResultSet _in(String start, Iterable<String> values, [String end = '']) => _db.select(
      '$start (${List.filled(values.length, '?').join(', ')})$end', values.toList());

  /// Every tag in one of the ways it is written, and how many notes [search] finds for it,
  /// which includes `#a/b` for `#a`. The one that most notes have comes first.
  List<NoteTag> tags() => _tags ??= List.unmodifiable(_countTags());

  /// Until a note changes: they are asked for with every letter of a tag.
  List<NoteTag>? _tags;

  List<NoteTag> _countTags() {
    final all = {
      for (final row in _db.select('SELECT name, min(written) AS written, count(*) AS notes '
          'FROM tags GROUP BY name'))
        row['name'] as String: (name: row['written'] as String, notes: row['notes'] as int),
    };
    final above = {
      for (final name in all.keys)
        for (var at = name.indexOf('/'); at > 0; at = name.indexOf('/', at + 1))
          name.substring(0, at),
    };
    for (final name in above) {
      final tag = all[name];
      if (tag == null) continue;
      final row = _db.select(
          'SELECT count(DISTINCT note) AS notes FROM tags WHERE name = ? OR name GLOB ?',
          [name, '$name/*']).first;
      all[name] = (name: tag.name, notes: row['notes'] as int);
    }
    final names = all.keys.toList()
      ..sort((a, b) => switch (all[b]!.notes.compareTo(all[a]!.notes)) {
            0 => a.compareTo(b),
            final order => order,
          });
    return [for (final name in names) all[name]!];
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
    _mentions.close();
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
    _tags = null;
    final id = _put.select([path, title, snippet, modified, size, hash]).first['id'] as int;
    _clearText.execute([id]);
    _clearPictures.execute([id]);
    _mentions
      ..clear(id)
      ..names(id, path, title)
      ..mentions(id, body);
    final pictures = PictureName.all(body);
    for (final name in pictures) {
      _db.execute('INSERT INTO pictures VALUES (?, ?)', [id, name]);
      // Nobody searches for the digits in it.
      body = body.replaceAll('($name)', '()');
    }
    _putText.execute([id, title, body]);
  }

  void remove(String path) {
    _tags = null;
    final rows = _db.select('DELETE FROM notes WHERE path = ? RETURNING id', [path]);
    for (final row in rows) {
      _clearText.execute([row['id']]);
      _clearPictures.execute([row['id']]);
      _mentions.clear(row['id'] as int);
    }
  }

  static NoteSummary _summary(Row row) => NoteSummary(
        path: row['path'] as String,
        title: row['title'] as String,
        snippet: row['snippet'] as String,
        modified: DateTime.fromMillisecondsSinceEpoch(row['modified'] as int),
      );

  NoteSummary? summary(String path) => _db
      .select('SELECT path, title, snippet, modified FROM notes WHERE path = ?', [path])
      .map(_summary)
      .firstOrNull;

  /// Every note, the last changed first.
  List<NoteSummary> all() => [
        for (final row in _db.select(
            'SELECT path, title, snippet, modified FROM notes ORDER BY modified DESC, path'))
          _summary(row),
      ];

  /// How many notes [search] returns at most.
  static const mostFound = 200;

  /// Notes that hold every word and every tag of [query], best match first. The last
  /// letters of a word may be missing, so results appear while typing. A tag is also
  /// found by the first part of its name, and while its last letters are missing.
  List<NoteSummary> search(String query, {int limit = mostFound}) {
    final (:tags, :words) = TagQuery.of(query);
    final terms = [
      for (final match in _word.allMatches(words)) '"${match[0]}"*',
    ];
    if (terms.isEmpty && tags.isEmpty) return const [];
    final having = [
      for (final tag in tags)
        'n.id IN (SELECT note FROM tags WHERE name = ? OR name GLOB ?'
            "${tag.isOpen ? ' OR name GLOB ?' : ''})",
    ].join(' AND ');
    final names = [
      for (final tag in tags) ...[
        tag.name,
        '${tag.name}/*',
        if (tag.isOpen) '${tag.name}*',
      ],
    ];
    if (terms.isEmpty) {
      return [
        for (final row in _db.select(
            'SELECT path, title, snippet, modified FROM notes n WHERE $having '
            'ORDER BY modified DESC, path LIMIT ?',
            [...names, limit]))
          _summary(row),
      ];
    }
    return [
      for (final row in _db.select(
        'SELECT n.path, n.title, n.modified, highlight(text, 0, char(1), char(2)) AS marked, '
        "snippet(text, 1, char(1), char(2), ' … ', 18) AS snippet "
        'FROM text JOIN notes n ON n.id = text.rowid '
        'WHERE text MATCH ? ${having.isEmpty ? '' : 'AND $having '}'
        'ORDER BY bm25(text, 8.0, 1.0), n.modified DESC LIMIT ?',
        [terms.join(' '), ...names, limit],
      ))
        _result(row),
    ];
  }

  static final _spaces = RegExp(r'\s+');

  /// What the search puts around a word that it found.
  static final _marked = RegExp('\x01([^\x02]*)\x02');
  static final _marks = RegExp('[\x01\x02]');

  /// The excerpt can begin or end in the middle of a link.
  static String _withoutRest(String line) =>
      plainLine(line).replaceAll('[[', '').replaceAll(']]', '');

  static NoteSummary _result(Row row) {
    final title = row['title'] as String, snippet = row['snippet'] as String;
    final found = {
      for (final text in [row['marked'] as String, snippet])
        for (final match in _marked.allMatches(text))
          for (final word in _word.allMatches(match[1]!)) word[0]!,
    };
    final lines = [
      for (final line in snippet.replaceAll(_marks, '').split('\n').map(_withoutRest))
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

/// Writes the links and tags of a note, and what links can call it.
class _Mentions {
  _Mentions(Database db)
      : _putLink = db.prepare('INSERT INTO links VALUES (?, ?, ?)', persistent: true),
        _putName = db.prepare('INSERT INTO names VALUES (?, ?)', persistent: true),
        _putTag = db.prepare('INSERT INTO tags VALUES (?, ?, ?)', persistent: true),
        _clear = [
          for (final table in ['links', 'names', 'tags'])
            db.prepare('DELETE FROM $table WHERE note = ?', persistent: true),
        ];

  final PreparedStatement _putLink, _putName, _putTag;
  final List<PreparedStatement> _clear;

  void clear(int note) {
    for (final statement in _clear) {
      statement.execute([note]);
    }
  }

  void names(int note, String path, String title) {
    for (final key in keysOf((path: path, title: title))) {
      _putName.execute([note, key]);
    }
  }

  void mentions(int note, String body) {
    final (:links, :tags) = mentionsIn(body);
    for (final name in links) {
      for (final key in keysFor(name)) {
        _putLink.execute([note, name, key]);
      }
    }
    for (final MapEntry(:key, :value) in tags.entries) {
      _putTag.execute([note, key, value]);
    }
  }

  void close() {
    for (final statement in [_putLink, _putName, _putTag, ..._clear]) {
      statement.close();
    }
  }
}
