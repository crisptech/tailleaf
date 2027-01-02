import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/widgets.dart';

import '../editor/markdown_controller.dart';
import '../editor/picture_cache.dart';
import '../editor/suggestions.dart';
import '../sync/merge.dart';
import '../sync/sync_state.dart';
import '../vault/note_file.dart';
import '../vault/note_index.dart';
import '../vault/note_links.dart';
import '../vault/note_store.dart';
import '../vault/picture_name.dart';
import '../vault/vault.dart';

/// One note on screen. [note] is null until there is text worth a file.
class EditSession {
  EditSession(this.note, {bool showMarks = false, PictureCache? pictures})
      : startedEmpty = note == null,
        controller = MarkdownController(
          text: note?.content.text ?? '',
          showMarks: showMarks,
          pictures: pictures,
        ),
        _start = '';

  /// A note that a link leads to, but that does not exist yet. It gets a file once more
  /// than [title] is in it.
  EditSession.called(String title, {bool showMarks = false, PictureCache? pictures})
      : startedEmpty = true,
        _start = '# $title\n',
        controller = MarkdownController(showMarks: showMarks, pictures: pictures) {
    controller.value = TextEditingValue(
      text: _start,
      selection: TextSelection.collapsed(offset: _start.length),
    );
  }

  /// What was there before anything was typed.
  final String _start;

  OpenNote? note;
  final MarkdownController controller;

  /// A note begun here is thrown away again if it is left empty.
  final bool startedEmpty;

  bool get dirty => controller.text != (note?.content.text ?? _start);
}

/// The notes and the one being edited.
///
/// Everything that touches files runs one after the other through [_inOrder].
/// Typing can happen at any moment in between, so each step checks for new text
/// before it lets go of a note. A note that cannot be saved is never left.
class NotesModel extends ChangeNotifier {
  NotesModel(this._store, {this._showMarks = false}) {
    _subscription = _store.changes.listen((_) => _filesChanged());
    shared = sync?.state?.shared ?? const {};
    _states = sync?.states.listen((state) {
      if (setEquals(state.shared, shared)) return;
      shared = state.shared;
      _changed();
    });
  }

  static const saveDelay = Duration(milliseconds: 400);
  static const retryDelay = Duration(seconds: 3);

  final NoteStore _store;

  SyncControl? get sync => _store.sync;

  /// The notes that other people can read.
  late Set<String> shared;
  StreamSubscription<SyncState>? _states;

  /// Whether the notes are encrypted on the disk.
  bool get isSealed => _store.isSealed;
  Future<Protection> protection() => _store.protection();
  Future<void> sealStrays() => _inOrder(() async {
        await _store.sealStrays();
        await _reload();
      });

  /// What the open note shows. Kept for the next one, which often comes back.
  late final pictures = PictureCache((name) => _store.picture(name.path));

  /// The file of a picture, or null if it is not here.
  Future<Uint8List?> picture(PictureName name) => _store.picture(name.path);

  /// Stores [files] and shows them in [target], at its cursor. The files come first, so
  /// a note never mentions a picture that was not saved.
  Future<void> addPictures(EditSession target, List<Uint8List> files) async {
    if (files.isEmpty) return;
    final lines = <String>[];
    String? problem;
    for (final bytes in files) {
      try {
        lines.add(await _inOrder(() => _store.addPicture(bytes)));
      } on VaultException catch (e) {
        problem = e.message;
      }
    }
    if (_disposed || session != target) {
      return _say('The note was closed, so no picture was added.');
    }
    target.controller.addPictures(lines);
    if (problem != null) _say(problem);
  }

  Future<String?> lastNote() => _store.lastNote();
  void setLastNote(String? path) => _store.setLastNote(path).ignore();

  /// Whether the editor shows `#` and `**` or only what they do.
  bool get showMarks => _showMarks;
  bool _showMarks;
  set showMarks(bool value) {
    _showMarks = value;
    session?.controller.showMarks = value;
    _changed();
  }
  late final StreamSubscription<void> _subscription;

  List<NoteSummary> notes = const [];

  /// Null while not searching.
  List<NoteSummary>? results;
  String query = '';

  /// False until the first list has arrived.
  bool ready = false;

  EditSession? session;

  /// Why the open note is not saved. Null if all is well.
  String? saveError;

  /// Something to tell once, such as "Moved to trash".
  final messages = StreamController<Message>.broadcast();

  Timer? _saveTimer;
  Future<void> _last = Future.value();
  String _lastText = '';
  int _searches = 0;
  int _opens = 0;
  bool _disposed = false;

  Future<T> _inOrder<T>(Future<T> Function() work) {
    final result = _last.then((_) => work());
    _last = result.then((_) {}, onError: (_) {});
    return result;
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  // ----------------------------------------------------------- links and tags

  /// The notes that link to the open one.
  List<NoteSummary> linkedFrom = const [];
  int _looks = 0;

  Future<void> _lookForLinks() async {
    final turn = ++_looks;
    final path = session?.note?.path;
    List<NoteSummary> found = const [];
    try {
      if (path != null) found = await _store.linkedFrom(path);
    } on VaultException {
      // The next change looks again.
    }
    if (turn != _looks || _disposed || found.isEmpty && linkedFrom.isEmpty) return;
    linkedFrom = found;
    _changed();
  }

  /// The titles of the other notes that link to one at [paths].
  Future<List<String>> linkingTo(Iterable<String> paths) async {
    final found = <String, String>{};
    for (final path in paths) {
      for (final note in await _store.linkedFrom(path)) {
        if (!paths.contains(note.path)) found[note.path] = note.title;
      }
    }
    return [...found.values];
  }

  Iterable<Named> get _named =>
      notes.map((note) => (path: note.path, title: note.title));

  /// Whether there is a note for a link to [name].
  bool knows(String name) => noteCalled(name, _named, from: session?.note?.path) != null;

  /// The notes that links led through to the open one.
  final _trail = <String>[];
  bool get canGoBack => _trail.isNotEmpty;

  /// Opens the note that a link in the open one leads to, or begins it.
  Future<void> follow(String name) => _go(() {
        final own = session?.note?.path;
        final found = noteCalled(name, _named, from: own);
        if (found != null) return found.path == own ? null : _show(found.path);
        final title = name.split(RegExp(r'[/\\]')).last.trim();
        _use(EditSession.called(title, showMarks: _showMarks, pictures: pictures));
      });

  /// Opens another note, from which [goBack] returns to this one.
  Future<void> visit(String path) => _go(() => _show(path));

  Future<void> _go(FutureOr<void> Function() open) {
    final turn = ++_opens;
    return _inOrder(() async {
      if (turn != _opens || !await _leave()) return;
      final before = session;
      // Leaving may have given it a name.
      final path = before?.note?.path;
      await open();
      if (path == null || session == before) return;
      _trail.add(path);
      _changed();
    });
  }

  Future<void> goBack() {
    final turn = ++_opens;
    return _inOrder(() async {
      if (turn != _opens || _trail.isEmpty || !await _leave()) return;
      final before = session;
      final path = _trail.removeLast();
      await _show(path);
      // It may be gone. Then nothing changes but the way back.
      if (session == before) _changed();
    });
  }

  /// How many suggestions there are at most.
  static const _offered = 6;

  /// The titles in small letters, for [_lowerOf]. Made once for each list of notes.
  List<String> _lower = const [];
  List<NoteSummary>? _lowerOf;

  /// Finds notes or tags for what is being typed.
  FutureOr<List<Suggestion>> suggest(LinkKind kind, String query) =>
      kind == LinkKind.tag ? _suggestTags(query) : _suggestNotes(query);

  List<Suggestion> _suggestNotes(String query) {
    if (!identical(_lowerOf, notes)) {
      _lowerOf = notes;
      _lower = [for (final note in notes) note.title.toLowerCase()];
    }
    final wanted = query.trim().toLowerCase();
    final own = session?.note?.path;
    final ranks = [<NoteSummary>[], <NoteSummary>[], <NoteSummary>[]];
    var exists = wanted.isEmpty;
    for (var i = 0; i < _lower.length && ranks[0].length < _offered; i++) {
      if (notes[i].path == own) continue;
      final title = _lower[i];
      final at = title.indexOf(wanted);
      if (at < 0) continue;
      final rank = at == 0 ? 0 : title.contains(' $wanted') ? 1 : 2;
      if (ranks[rank].length < _offered) ranks[rank].add(notes[i]);
    }
    final found = ranks.expand((rank) => rank).take(_offered).toList();
    exists = exists || found.any((note) => note.title.toLowerCase() == wanted);
    final fresh = exists ? null : linkToNew(query);
    return [
      for (final note in found.take(fresh == null ? _offered : _offered - 1))
        Suggestion(
          note.title,
          ({required inTable}) =>
              linkTo((path: note.path, title: note.title), _named, inTable: inTable),
          detail: found.where((other) => other.title == note.title).length > 1
              ? note.path.substring(0, note.path.length - 3)
              : note.path.contains('/')
                  ? note.path.substring(0, note.path.lastIndexOf('/'))
                  : '',
        ),
      if (fresh != null)
        Suggestion('New note "${query.trim()}"', ({required inTable}) => fresh, isNew: true),
    ];
  }

  Future<List<Suggestion>> _suggestTags(String query) async {
    final wanted = query.toLowerCase();
    return [
      for (final tag in _tagsFor(await _store.tags(), wanted)
          .where((tag) => tag.name.toLowerCase() != wanted)
          .take(_offered))
        Suggestion('#${tag.name}', ({required inTable}) => '#${tag.name}',
            detail: tag.notes == 1 ? '1 note' : '${tag.notes} notes'),
    ];
  }

  static Iterable<NoteTag> _tagsFor(List<NoteTag> all, String start) =>
      all.where((tag) => tag.name.toLowerCase().startsWith(start));

  void _say(String text, {VoidCallback? undo}) {
    if (!_disposed) messages.add(Message(text, undo: undo));
  }

  /// Shows what the index knows at once, then looks at the files.
  Future<void> start({String? lastOpen}) => _inOrder(() async {
        notes = await _store.list();
        ready = true;
        Future<void> showLast() async {
          final wanted = session == null && _opens == 0;
          if (wanted && notes.any((n) => n.path == lastOpen)) await _show(lastOpen!);
        }

        await showLast();
        _changed();
        await _refresh();
        // A new index only knows the note now.
        await showLast();
      });

  Future<void> _refresh() async {
    try {
      if (await _store.refresh()) await _reload();
    } on VaultException catch (e) {
      _say(e.message);
    }
  }

  Future<void> _reload() async {
    notes = await _store.list();
    if (query.trim().isNotEmpty) await _find(query);
    _changed();
    unawaited(_lookForLinks());
  }

  // ------------------------------------------------------------------ search

  Future<void> search(String text) async {
    query = text;
    final turn = ++_searches;
    if (text.trim().isEmpty) {
      results = null;
      tags = const [];
      _changed();
      return;
    }
    if (await _find(text, () => turn == _searches)) _changed();
  }

  /// The tags to choose from while one is typed in the search.
  List<NoteTag> tags = const [];

  Future<bool> _find(String text, [bool Function()? isWanted]) async {
    final found = await _store.search(text);
    final open = TagQuery.openIn(text);
    final offered = open == null
        ? const <NoteTag>[]
        : _tagsFor(await _store.tags(), open).toList();
    if (!(isWanted?.call() ?? text == query)) return false;
    results = found;
    // The one that stands there already is no choice.
    final isDone = offered.length == 1 && offered.single.name.toLowerCase() == open;
    tags = isDone ? const [] : offered;
    return true;
  }

  // -------------------------------------------------------------------- open

  void _use(EditSession? next) {
    final old = session;
    old?.controller.removeListener(_textChanged);
    session = next;
    _lastText = next?.controller.text ?? '';
    next?.controller.addListener(_textChanged);
    saveError = null;
    linkedFrom = const [];
    _changed();
    unawaited(_lookForLinks());
    // The editor still holds the old controller until the next frame.
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.controller.dispose());
    }
  }

  Future<void> open(String path) {
    final turn = ++_opens;
    return _inOrder(() async {
      if (turn != _opens || session?.note?.path == path) return;
      if (!await _leave()) return;
      _trail.clear();
      await _show(path);
    });
  }

  Future<void> _show(String path) async {
    try {
      final note = await _store.open(path);
      if (session?.dirty ?? false) return;
      _use(EditSession(note, showMarks: _showMarks, pictures: pictures));
    } on VaultException catch (e) {
      _say(e.message);
    }
  }

  Future<void> startNote() {
    _opens++;
    return _inOrder(() async {
      final current = session;
      if (current != null && current.note == null && current.controller.text.isEmpty) return;
      if (await _leave()) {
        _trail.clear();
        _use(EditSession(null, showMarks: _showMarks, pictures: pictures));
      }
    });
  }

  /// Saves and closes the note. False if it could not be saved, in which case it
  /// stays open.
  Future<bool> closeNote() {
    _opens++;
    return _inOrder(() async {
      if (!await _leave()) return false;
      _trail.clear();
      _use(null);
      return true;
    });
  }

  Future<bool> _leave() async {
    final current = session;
    if (current == null) return true;
    if (!await _saveAll(current)) return false;
    final note = current.note;
    if (note == null) return true;
    if (current.startedEmpty && note.content.text.trim().isEmpty) {
      try {
        await _store.delete(note.path);
      } on VaultException {
        // An empty file stays behind. Nothing is lost.
      }
      if (current.dirty) {
        // Something was typed after all, so it needs a file again.
        current.note = null;
        if (!await _saveAll(current)) return false;
      }
      await _reload();
      return true;
    }
    await _giveName(current);
    return !current.dirty || await _saveAll(current);
  }

  Future<void> _giveName(EditSession current) async {
    final before = current.note!;
    try {
      current.note = await _store.nameAfterTitle(before);
      if (current.note!.path != before.path) await _reload();
    } on VaultException {
      // It keeps its old name.
    }
  }

  // -------------------------------------------------------------------- save

  void _textChanged() {
    final text = session!.controller.text;
    if (identical(text, _lastText)) return;
    _lastText = text;
    // Not restarted by every key, so long typing is saved all the way through.
    _saveTimer ??= Timer(saveDelay, () {
      _saveTimer = null;
      save();
    });
  }

  /// Writes the open note now. False if that failed.
  Future<bool> save() => _inOrder(() async {
        final current = session;
        if (current == null) return true;
        if (!await _saveOnce(current)) return false;
        final note = current.note;
        // The first line is finished once the cursor has left it.
        if (note != null) {
          final text = note.content.text;
          var end = 0;
          for (final line in text.split('\n')) {
            end += line.length;
            if (plainLine(line).isNotEmpty) break;
            end++;
          }
          if (current.controller.selection.baseOffset > end) await _giveName(current);
        }
        return true;
      });

  Future<bool> _saveAll(EditSession current) async {
    while (current.dirty) {
      final before = current.note;
      if (!await _saveOnce(current)) return false;
      // Only spaces, in a note without a file.
      if (before == null && current.note == null) return true;
    }
    return true;
  }

  Future<bool> _saveOnce(EditSession current) async {
    if (!current.dirty) return true;
    final text = current.controller.text;
    try {
      final note = current.note;
      if (note == null) {
        if (text.trim().isEmpty) return true;
        current.note = await _store.create(text);
      } else {
        final result = await _store.save(note, text);
        _takeOver(current, text, result.note);
        if (result.conflict != null) {
          _say('This note was changed by another program. Your version is kept as a copy.');
        }
      }
      saveError = null;
      await _reload();
      return true;
    } on VaultException catch (e) {
      saveError = e.message;
      _saveTimer ??= Timer(retryDelay, () {
        _saveTimer = null;
        save();
      });
      _changed();
      return false;
    }
  }

  // ----------------------------------------------------------- other programs

  Future<void> _filesChanged() => _inOrder(() async {
        pictures.retry();
        await _reload();
        final current = session;
        final note = current?.note;
        if (current == null || note == null) return;
        try {
          final fresh = await _store.open(note.path);
          if (fresh.hash != note.hash || fresh.path != note.path) {
            _takeOver(current, note.content.text, fresh);
            _changed();
          }
        } on VaultException {
          // Deleted or moved. Unsaved text stays on screen, and gets a file again.
          if (current.dirty || notes.any((n) => n.path == note.path)) return;
          _use(null);
          _say('The open note was deleted or moved on another device or in another program.');
        }
      });

  /// Puts what is in the file now on the screen. [base] is the text that both the
  /// file and the screen came from. What was typed since stays.
  void _takeOver(EditSession current, String base, OpenNote fresh) {
    final controller = current.controller;
    final mine = controller.text;
    current.note = fresh;
    final text = mergeTexts(base, mine, fresh.content.text,
        source: fresh.source ?? 'in another program');
    if (text == mine) return;
    final cursor = controller.selection;
    if (current == session) _lastText = text;
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection(
        baseOffset: moveOffset(mine, text, cursor.baseOffset),
        extentOffset: moveOffset(mine, text, cursor.extentOffset),
      ),
    );
    if (current.dirty) {
      _saveTimer ??= Timer(saveDelay, () {
        _saveTimer = null;
        save();
      });
    }
  }

  // ------------------------------------------------------------------ delete

  Future<void> delete(String path) => _inOrder(() async {
        try {
          final current = session;
          if (current?.note?.path == path) {
            if (!await _saveAll(current!)) return;
            path = current.note!.path;
          }
          final trashed = await _store.delete(path);
          if (current != null && current.note?.path == path) {
            if (current.dirty) {
              // Typed in the last moment: that text gets a file of its own.
              current.note = null;
              await _saveAll(current);
            } else {
              _use(null);
            }
          }
          await _reload();
          _say('Note deleted.', undo: () => _restore(trashed, path));
        } on VaultException catch (e) {
          await _reload();
          _say(e.message);
        }
      });

  Future<void> _restore(String trashed, String path) => _inOrder(() async {
        try {
          final restored = await _store.restore(trashed, path);
          await _reload();
          if (session == null) await _show(restored);
        } on VaultException catch (e) {
          _say(e.message);
        }
      });

  /// Puts the notes at [paths] into [private] and removes them here, on all devices.
  /// Returns why some of them stayed, if any did. [onMoved] gets each that is gone.
  Future<String?> moveTo(
    PrivateStore private,
    List<String> paths, {
    required void Function(String path) onMoved,
    void Function(int done, int all)? onProgress,
  }) async {
    String? problem;
    for (final (i, chosen) in paths.indexed) {
      onProgress?.call(i, paths.length);
      await _inOrder(() async {
        var path = chosen;
        try {
          if (session case final current? when current.note?.path == path) {
            if (!await _leave()) throw VaultException(saveError ?? 'It could not be saved.');
            // It may have got another name, or was empty and is gone.
            final note = current.note;
            _use(null);
            if (note == null || !notes.any((n) => n.path == note.path)) return;
            path = note.path;
          }
          final note = await _store.take(path);
          final letter = await private.moveIn(note);
          if (await sync!.moveAway(note, letter)) {
            onMoved(path);
          } else {
            problem = '"$path" was changed just now, so it is in both places.';
          }
        } on VaultException catch (e) {
          problem = '"$path" was not moved. ${e.message}';
        }
      });
    }
    await _inOrder(() async {
      await sync!.movedAway();
      await _reload();
    });
    return problem;
  }

  /// Shows what is there now, after something changed it from outside.
  Future<void> reload() => _inOrder(_reload);

  Future<List<TrashedNote>> deletedNotes() => _inOrder(_store.trash);

  /// Puts a deleted note back. Throws [VaultException] if that fails.
  Future<void> putBack(TrashedNote note) => _inOrder(() async {
        await _store.restore(note.path, note.from);
        await _reload();
      });

  /// Completes when the files are closed, after [dispose].
  Future<void> get stopped => _stopped.future;
  final _stopped = Completer<void>();

  /// Call after [closeNote].
  @override
  void dispose() {
    _disposed = true;
    _saveTimer?.cancel();
    _subscription.cancel();
    _states?.cancel();
    messages.close();
    session?.controller.dispose();
    pictures.dispose();
    _stopped.complete(_store.stop());
    super.dispose();
  }
}

class Message {
  const Message(this.text, {this.undo});

  final String text;
  final VoidCallback? undo;
}
