import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../editor/markdown_controller.dart';
import '../editor/picture_cache.dart';
import '../sync/merge.dart';
import '../vault/note_file.dart';
import '../vault/note_index.dart';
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
        );

  OpenNote? note;
  final MarkdownController controller;

  /// A note begun here is thrown away again if it is left empty.
  final bool startedEmpty;

  bool get dirty => controller.text != (note?.content.text ?? '');
}

/// The notes and the one being edited.
///
/// Everything that touches files runs one after the other through [_inOrder].
/// Typing can happen at any moment in between, so each step checks for new text
/// before it lets go of a note. A note that cannot be saved is never left.
class NotesModel extends ChangeNotifier {
  NotesModel(this._store, {this._showMarks = false}) {
    _subscription = _store.changes.listen((_) => _filesChanged());
  }

  static const saveDelay = Duration(milliseconds: 400);
  static const retryDelay = Duration(seconds: 3);

  final NoteStore _store;

  SyncControl? get sync => _store.sync;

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
    if (query.trim().isNotEmpty) results = await _store.search(query);
    _changed();
  }

  // ------------------------------------------------------------------ search

  Future<void> search(String text) async {
    query = text;
    final turn = ++_searches;
    if (text.trim().isEmpty) {
      results = null;
      _changed();
      return;
    }
    final found = await _store.search(text);
    if (turn != _searches) return;
    results = found;
    _changed();
  }

  // -------------------------------------------------------------------- open

  void _use(EditSession? next) {
    final old = session;
    old?.controller.removeListener(_textChanged);
    session = next;
    _lastText = next?.controller.text ?? '';
    next?.controller.addListener(_textChanged);
    saveError = null;
    _changed();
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
      if (current != null && current.note == null && !current.dirty) return;
      if (await _leave()) {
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
