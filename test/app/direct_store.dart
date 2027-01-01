import 'dart:async';
import 'dart:typed_data';

import 'package:tailleaf/vault/note_index.dart';
import 'package:tailleaf/vault/note_store.dart';
import 'package:tailleaf/vault/vault.dart';

/// The real vault without its isolate, for tests with a fake clock.
class DirectStore implements NoteStore {
  DirectStore(this.vault);

  final Vault vault;

  /// Makes every save fail, like a full or locked disk.
  bool broken = false;

  void afterWrite() {}

  /// Runs just before the answer of a slow call arrives.
  void Function()? meanwhile;

  final _changes = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => _changes.stream;

  void otherProgram() {
    if (vault.refresh()) _changes.add(null);
  }

  Future<T> _run<T>(T Function() work, {bool writes = false}) async {
    if (writes && broken) throw const VaultException('The disk is full.');
    final result = work();
    if (writes) afterWrite();
    await Future<void>.value();
    meanwhile?.call();
    return result;
  }

  @override
  Future<List<NoteSummary>> list() => _run(vault.list);
  @override
  Future<MovingNote> take(String path) => _run(() => vault.take(path));
  @override
  Future<List<TrashedNote>> trash() => _run(vault.trash);
  @override
  Future<List<NoteSummary>> search(String query) => _run(() => vault.search(query));
  @override
  Future<List<NoteSummary>> linkedFrom(String path) => _run(() => vault.linkedFrom(path));
  @override
  Future<List<NoteTag>> tags() => _run(vault.tags);
  @override
  Future<bool> refresh() => _run(vault.refresh);
  @override
  Future<OpenNote> open(String path) => _run(() => vault.open(path));
  @override
  Future<OpenNote> create(String text) => _run(() => vault.create(text), writes: true);
  @override
  Future<SaveResult> save(OpenNote note, String text) =>
      _run(() => vault.save(note, text), writes: true);
  @override
  Future<OpenNote> nameAfterTitle(OpenNote note) =>
      _run(() => vault.nameAfterTitle(note), writes: true);
  @override
  Future<String> delete(String path) => _run(() => vault.delete(path), writes: true);
  @override
  Future<String> restore(String trashed, String path) =>
      _run(() => vault.restore(trashed, path), writes: true);
  @override
  Future<String> addPicture(Uint8List bytes) => _run(() => vault.addPicture(bytes), writes: true);
  @override
  Future<Uint8List?> picture(String path) => _run(() => vault.picture(path));
  @override
  SyncControl? sync;
  @override
  bool get isSealed => vault.isSealed;
  @override
  Future<Protection> protection() async => Protection(sealed: vault.isSealed);
  @override
  Future<void> sealStrays() async {}
  @override
  Future<String?> lastNote() async => vault.lastNote;
  @override
  Future<void> setLastNote(String? path) async => vault.lastNote = path;
  @override
  Future<void> stop() async {
    vault.close();
    await _changes.close();
  }
}
