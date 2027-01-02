import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sodium/sodium_sumo.dart' show SecureKey;

import '../share/sharing.dart';
import '../sync/letters.dart';
import '../sync/local_network.dart';
import '../sync/sync_engine.dart';
import '../sync/sync_state.dart';
import 'boxes.dart';
import 'convert.dart';
import 'key_file.dart';
import 'note_index.dart';
import 'note_store.dart';
import 'vault.dart';

part 'box_service.dart';

/// What an isolate of notes is told at its start.
typedef _Setup = (VaultPlace, String?, KeptKey?, SyncSetup?, BoxSetup?);

/// What it answers: where commands go, whether the notes are encrypted, and which
/// private folder it is.
typedef _Started = (SendPort, bool, String?);

/// Runs a [Vault] in its own isolate, so that a slow disk never freezes the
/// window. Calls run one at a time, in the order they were made. Sync runs there
/// too, between the calls.
class VaultService implements NoteStore {
  VaultService._(this._isolate, this._commands, this._replies, bool syncs, this.isSealed) {
    if (syncs) _sync = _Sync(this);
    _subscription = _replies.listen(_receive);
  }

  /// Throws [VaultLocked] if the notes are encrypted and there is no [secret], which
  /// is the passphrase or the recovery key, and [WrongSecret] if it is wrong. [key]
  /// opens them as well.
  static Future<VaultService> start({
    required String root,
    required String indexFile,
    String? keyCopy,
    String? secret,
    KeptKey? key,
    SyncSetup? sync,
  }) async {
    final place =
        VaultPlace(root: root, index: indexFile, book: sync?.bookFile, keyCopy: keyCopy);
    final (isolate, (commands, sealed, _), replies) =
        await _spawn((place, secret, key, sync, null));
    return VaultService._(isolate, commands, replies, sync != null, sealed);
  }

  static Future<(Isolate, _Started, ReceivePort)> _spawn(_Setup setup) async {
    final ready = ReceivePort();
    final replies = ReceivePort();
    final isolate = await Isolate.spawn(
      _main,
      (setup, ready.sendPort, replies.sendPort, Isolate.current.controlPort),
      debugName: 'vault',
    );
    final first = await ready.first;
    if (first is! _Started) {
      replies.close();
      isolate.kill();
      throw first is VaultException ? first : VaultException('$first');
    }
    return (isolate, first, replies);
  }

  /// Does [work] in an isolate of its own. No vault may be open at [place].
  static Future<T> _convert<T>(
    VaultPlace place,
    void Function(int done, int all)? onProgress,
    T Function(Converter converter, Progress report) work,
  ) async {
    final steps = ReceivePort();
    steps.listen((step) {
      final (int done, int all) = step as (int, int);
      onProgress?.call(done, all);
    });
    try {
      return await _run(place, steps.sendPort, work);
    } finally {
      steps.close();
    }
  }

  static Future<T> _run<T>(VaultPlace place, SendPort steps,
          T Function(Converter converter, Progress report) work) =>
      Isolate.run(() {
        try {
          return work(Converter(place, loadSodium()),
              (done, all) => steps.send((done, all)));
        } on FileSystemException catch (e) {
          throw VaultException(
              'A file could not be read or written: ${e.osError?.message ?? e.message} (${e.path})');
        }
      });

  /// Encrypts all notes of the vault at [place]. Returns the recovery key.
  static Future<String> encrypt(VaultPlace place, String passphrase,
          {void Function(int done, int all)? onProgress}) =>
      _convert(place, onProgress, _encrypting(passphrase));

  /// Makes readable files of them again.
  static Future<void> decrypt(VaultPlace place, String secret,
          {void Function(int done, int all)? onProgress}) =>
      _convert(place, onProgress, _decrypting(secret));

  /// Returns the new recovery key.
  static Future<String> changePassphrase(VaultPlace place, String secret, String passphrase) =>
      _convert(place, null, _changing(secret, passphrase));

  /// The key of the notes itself, if [secret] opens them.
  static Future<KeptKey> keyOf(VaultPlace place, String secret) =>
      _convert(place, null, _keeping(secret));

  static KeptKey Function(Converter, Progress) _keeping(String secret) => (converter, _) =>
      (converter.place.readKey() ?? (throw const VaultException('The notes are not encrypted.')))
          .keep(converter.sodium, secret);

  static String Function(Converter, Progress) _encrypting(String passphrase) =>
      (converter, report) => converter.turnOn(passphrase, onProgress: report);
  static void Function(Converter, Progress) _decrypting(String secret) =>
      (converter, report) => converter.turnOff(secret, onProgress: report);
  static String Function(Converter, Progress) _changing(String secret, String passphrase) =>
      (converter, _) => converter.change(secret, passphrase);

  @override
  final bool isSealed;

  final Isolate _isolate;
  final SendPort _commands;
  final ReceivePort _replies;
  late final StreamSubscription<Object?> _subscription;
  final _waiting = <int, Completer<Object?>>{};
  final _changes = StreamController<void>.broadcast();
  var _next = 0;

  _Sync? _sync;

  @override
  SyncControl? get sync => _sync;

  @override
  Stream<void> get changes => _changes.stream;

  void _receive(Object? message) {
    switch (message) {
      case (final int id, final Object? value, null, null):
        _waiting.remove(id)?.complete(value);
      case (final int id, _, final Object error, final StackTrace? stack):
        _waiting.remove(id)?.completeError(error, stack);
      case final SyncState state:
        _sync!._receive(state);
      case _Letters(:final box?):
        _sync?._letters.add(box);
      case _Letters():
        if (this case final BoxService service when !service._written.isClosed) {
          service._written.add(null);
        }
      case null:
        _changes.add(null);
    }
  }

  /// [work] takes the [Vault] or the [SyncEngine].
  Future<T> _call<T>(Function work) async {
    final id = _next++;
    final done = Completer<Object?>();
    _waiting[id] = done;
    _commands.send((id, work));
    return await done.future as T;
  }

  // Static helpers, so that the closures sent over hold only their arguments.
  static List<NoteSummary> Function(Vault) _search(String query) =>
      (vault) => vault.search(query);
  static List<NoteSummary> Function(Vault) _linkedFrom(String path) =>
      (vault) => vault.linkedFrom(path);
  static List<NoteTag> _tags(Vault vault) => vault.tags();
  static OpenNote Function(Vault) _open(String path) => (vault) => vault.open(path);
  static OpenNote Function(Vault) _create(String text) => (vault) => vault.create(text);
  static SaveResult Function(Vault) _save(OpenNote note, String text) =>
      (vault) => vault.save(note, text);
  static OpenNote Function(Vault) _name(OpenNote note) =>
      (vault) => vault.nameAfterTitle(note);
  static String Function(Vault) _delete(String path) => (vault) => vault.delete(path);
  static String Function(Vault) _restore(String trashed, String path) =>
      (vault) => vault.restore(trashed, path);
  static String Function(Vault) _addPicture(Uint8List bytes) =>
      (vault) => vault.addPicture(bytes);
  static Uint8List? Function(Vault) _picture(String path) => (vault) => vault.picture(path);
  static List<NoteSummary> _list(Vault vault) => vault.list();
  static List<TrashedNote> _trash(Vault vault) => vault.trash();
  static bool _refresh(Vault vault) => vault.refresh();
  static void _close(Vault vault) => vault.close();
  static String? _lastNote(Vault vault) => vault.lastNote;
  static void Function(Vault) _setLastNote(String? path) => (vault) => vault.lastNote = path;

  static Converter _converter(Vault vault) =>
      Converter(VaultPlace(root: vault.root.path, index: ''), vault.keys!.sodium);
  static Protection _protection(Vault vault) => Protection(
        sealed: vault.isSealed,
        damaged: vault.damaged,
        strays: vault.isSealed ? _converter(vault).strays : 0,
      );
  static void _sealStrays(Vault vault) {
    if (!vault.isSealed) return;
    _converter(vault).absorb(vault.keys!);
    vault.refresh();
  }

  @override
  Future<Protection> protection() => _call(_protection);
  @override
  Future<void> sealStrays() => _call(_sealStrays);
  @override
  Future<String?> lastNote() => _call(_lastNote);
  @override
  Future<void> setLastNote(String? path) => _call(_setLastNote(path));

  @override
  Future<List<NoteSummary>> list() => _call(_list);
  @override
  Future<List<TrashedNote>> trash() => _call(_trash);
  @override
  Future<List<NoteSummary>> search(String query) => _call(_search(query));
  @override
  Future<List<NoteSummary>> linkedFrom(String path) => _call(_linkedFrom(path));
  @override
  Future<List<NoteTag>> tags() => _call(_tags);
  @override
  Future<bool> refresh() => _call(_refresh);
  @override
  Future<OpenNote> open(String path) => _call(_open(path));
  @override
  Future<OpenNote> create(String text) => _call(_create(text));
  @override
  Future<SaveResult> save(OpenNote note, String text) => _call(_save(note, text));
  @override
  Future<OpenNote> nameAfterTitle(OpenNote note) => _call(_name(note));
  @override
  Future<String> delete(String path) => _call(_delete(path));
  @override
  Future<String> restore(String trashed, String path) => _call(_restore(trashed, path));

  static MovingNote Function(Vault) _take(String path) => (vault) => vault.take(path);
  @override
  Future<MovingNote> take(String path) => _call(_take(path));

  @override
  Future<String> addPicture(Uint8List bytes) => _call(_addPicture(bytes));
  @override
  Future<Uint8List?> picture(String path) => _call(_picture(path));

  @override
  Future<void> stop() async {
    await _call(_close);
    await _subscription.cancel();
    _replies.close();
    await _changes.close();
    await _sync?._states.close();
    await _sync?._letters.close();
    _isolate.kill(priority: Isolate.immediate);
  }

  /// The vault at [place], or a [VaultException].
  static Vault _openVault(VaultPlace place, String? secret, KeptKey? key) {
    final root = Directory(place.root), index = File(place.index);
    // Loading the encryption costs start time, so plain notes do without.
    if (!place.isTouchedByEncryption) return Vault(root, index);
    final sodium = loadSodium();
    final converter = Converter(place, sodium)..tidy();
    final file = place.readKey();
    if (file == null) return Vault(root, index);
    if (secret == null && key == null) throw const VaultLocked();
    final data = key == null ? file.unlock(sodium, secret!) : file.unlockKept(sodium, key);
    final keys = VaultKeys(sodium, data);
    data.dispose();
    if (file.isClearing) converter.finishTurningOn(keys);
    // One of the two copies may be gone or damaged.
    place.mendKey(file.clearing(false));
    return Vault(root, File(VaultPlace.sealed(place.index)), keys: keys);
  }

  static void _main((_Setup, SendPort, SendPort, SendPort) start) {
    final (setup, ready, replies, owner) = start;
    final (place, secret, key, sync, box) = setup;
    final root = place.root;
    final Vault vault;
    Letters? letters;
    String? id;
    try {
      if (box == null) {
        vault = _openVault(place, secret, key);
      } else {
        final LetterKeys keys;
        (vault, id, keys) = BoxService._open(box, secret, key);
        letters = Letters(vault, LetterStore(Directory(box.home)), id, keys,
            name: box.name,
            mobile: box.mobile,
            onWritten: () => replies.send(const _Letters(null)));
      }
    } on VaultException catch (e) {
      ready.send(e);
      return;
    } catch (e) {
      ready.send(VaultException(box == null
          ? 'The notes folder cannot be used: $e'
          : 'This folder cannot be opened.'));
      return;
    }
    final commands = ReceivePort();
    ready.send((commands.sendPort, vault.isSealed, id));

    SyncEngine? engine;
    Timer? soon;
    void startSync() {
      if (sync == null || engine != null) return;
      try {
        engine = SyncEngine(
          vault,
          sync,
          // Many notes may arrive at once, and each time the app lists them all.
          onNotes: () => soon ??=
              Timer(Duration(milliseconds: engine?.isFilling ?? false ? 1000 : 80), () {
            soon = null;
            replies.send(null);
          }),
          onState: replies.send,
          onLetters: (box) => replies.send(_Letters(box)),
        );
        replies.send(engine!.state);
      } catch (e) {
        replies.send(SyncState(problem: 'Sync cannot start: $e'));
      }
    }

    // Programs often write a file in several steps, so wait until it is quiet.
    Timer? quiet;
    void changed() {
      quiet?.cancel();
      quiet = Timer(const Duration(milliseconds: 250), () {
        try {
          if (vault.refresh()) replies.send(null);
          engine?.replica.scan();
        } catch (_) {
          // The folder is gone for now. The next change tries again.
        }
      });
    }

    /// Takes in what came from other devices, and tells the screen.
    void readLetters() {
      if (letters!.read()) replies.send(null);
    }

    // What waits for another device must not wait for ever, see [Letters.patience].
    final again = letters == null
        ? null
        : Timer.periodic(const Duration(minutes: 1), (_) => readLetters());

    StreamSubscription<FileSystemEvent>? watching;
    try {
      // Nobody else writes into a private folder.
      watching = box != null ? null : Directory(root)
          .watch(recursive: true)
          .listen((event) {
        // Our own temporary files, and the settings of other programs.
        final path = p.relative(event.path, from: root);
        if (!p.split(path).any((part) => part.startsWith('.') && part != '.')) changed();
      }, onError: (_) => changed());
    } on FileSystemException {
      // Without watching, changes show up at the next start.
    }

    // If the app goes without a word, this must not go on alone: the next one to
    // open the notes would then not be the only one.
    final left = ReceivePort();
    Isolate(owner).addOnExitListener(left.sendPort);
    left.listen((_) async {
      quiet?.cancel();
      soon?.cancel();
      again?.cancel();
      commands.close();
      try {
        await engine?.stop();
        letters?.close();
        vault.close();
      } finally {
        Isolate.exit();
      }
    });

    void failed(int id, Object error, StackTrace stack) => replies.send(
        (id, null, error is VaultException ? error : VaultException('$error'), stack));

    commands.listen((message) async {
      final (int id, Function work) = message as (int, Function);
      if (work is FutureOr<Object?> Function(SyncEngine)) {
        try {
          if (engine == null) throw const VaultException('Sync has not started yet.');
          replies.send((id, await work(engine!), null, null));
        } catch (error, stack) {
          failed(id, error, stack);
        }
        return;
      }
      if (work is Object? Function(Letters)) {
        try {
          if (identical(work, BoxService._read)) {
            readLetters();
            replies.send((id, null, null, null));
          } else {
            replies.send((id, work(letters!), null, null));
          }
        } catch (error, stack) {
          failed(id, error, stack);
        }
        return;
      }
      if (identical(work, _close)) {
        again?.cancel();
        quiet?.cancel();
        soon?.cancel();
        unawaited(watching?.cancel());
        commands.close();
        left.close();
        await engine?.stop();
        letters?.close();
      }
      try {
        final value = (work as Object? Function(Vault))(vault);
        replies.send((id, value, null, null));
      } catch (error, stack) {
        failed(id, error, stack);
      }
      try {
        // Other devices get what this call changed.
        if (!identical(work, _close)) {
          engine?.replica.scan();
          letters?.scan();
        }
      } catch (_) {
        // The next call or change tries again.
      }
      // Sync needs to know the files as they are now.
      if (identical(work, _refresh)) {
        startSync();
        if (letters != null) readLetters();
      }
    });
  }
}

/// Letters came for the private folder [box], or the open one has new ones to send.
class _Letters {
  const _Letters(this.box);

  final String? box;
}

class _Sync implements SyncControl {
  _Sync(this._service);

  final VaultService _service;
  final _states = StreamController<SyncState>.broadcast();
  final _letters = StreamController<String>.broadcast();

  @override
  Stream<String> get letters => _letters.stream;

  static void _changed(SyncEngine engine) => engine.lettersChanged();
  static bool Function(SyncEngine) _moveAway(MovingNote note, String letter) =>
      (engine) => engine.replica.moveAway(note.path, note.hash, letter);
  static void _scrub(SyncEngine engine) => engine.replica.scrub();

  @override
  Future<void> lettersChanged() => _service._call(_changed);
  @override
  Future<bool> moveAway(MovingNote note, String letter) =>
      _service._call(_moveAway(note, letter));
  @override
  Future<void> movedAway() => _service._call(_scrub);

  @override
  SyncState? state;

  @override
  Stream<SyncState> get states => _states.stream;

  void _receive(SyncState next) {
    state = next;
    if (!_states.isClosed) _states.add(next);
  }

  static Future<String> Function(SyncEngine) _enter(String code) =>
      (engine) => engine.enterCode(code);
  static void Function(SyncEngine) _remove(String id) => (engine) => engine.remove(id);
  static Future<String> _fetch(SyncEngine engine) =>
      engine.updater?.fetch() ?? Future.error(const VaultException('There is no new version.'));
  static void Function(SyncEngine) _look(String? folder) =>
      (engine) => engine.updater?.folder = folder;
  static void Function(SyncEngine) _ask(String? web) => (engine) => engine.updater?.web = web;
  static Future<void> Function(SyncEngine) _check(String web) =>
      (engine) async => engine.updater?.check(web);
  static Future<void> _open(SyncEngine engine) => engine.openPairing();
  static void _close(SyncEngine engine) => engine.closePairing();
  static Future<void> _show(SyncEngine engine) => engine.showCode();
  static void _hide(SyncEngine engine) => engine.hideCode();
  static void _stopEntering(SyncEngine engine) => engine.cancelEntering();
  static void _wake(SyncEngine engine) => engine.wake();
  static void _sleep(SyncEngine engine) => engine.sleep();
  static void _rest(SyncEngine engine) => engine.rest();
  static void Function(SyncEngine) _stay(bool on) => (engine) => engine.stay(on);
  static void _network(SyncEngine engine) => engine.networkChanged();
  static void Function(SyncEngine) _networks(List<LocalNetwork> networks) =>
      (engine) => engine.setNetworks(networks);
  static void Function(SyncEngine) _use(bool on) => (engine) => engine.useNetwork(on);
  static Future<Sharing> Function(SyncEngine) _share(
          ShareStep step, String? person, String? name, String? path) =>
      (engine) => engine.share(step, person: person, name: name, path: path);
  static Future<void> _once(SyncEngine engine) => engine.syncOnce();
  static void _stopOnce(SyncEngine engine) => engine.stopOnce();

  @override
  Future<void> openPairing() => _service._call(_open);
  @override
  Future<void> closePairing() => _service._call(_close);
  @override
  Future<void> showCode() => _service._call(_show);
  @override
  Future<void> hideCode() => _service._call(_hide);
  @override
  Future<String> enterCode(String code) => _service._call(_enter(code));
  @override
  Future<void> cancelEntering() => _service._call(_stopEntering);
  @override
  Future<void> removeDevice(String id) => _service._call(_remove(id));
  @override
  Future<String> fetchUpdate() => _service._call(_fetch);
  @override
  Future<void> setUpdateFolder(String? folder) => _service._call(_look(folder));
  @override
  Future<void> setUpdateWeb(String? web) => _service._call(_ask(web));
  @override
  Future<void> checkForUpdate(String web) => _service._call(_check(web));
  @override
  Future<void> wake() => _service._call(_wake);
  @override
  Future<void> sleep() => _service._call(_sleep);
  @override
  Future<void> rest() => _service._call(_rest);
  @override
  Future<void> stay(bool on) => _service._call(_stay(on));
  @override
  Future<void> networkChanged() => _service._call(_network);
  @override
  Future<void> setNetworks(List<LocalNetwork> networks) => _service._call(_networks(networks));
  @override
  Future<void> useNetwork(bool on) => _service._call(_use(on));
  @override
  Future<Sharing> share(ShareStep step, {String? person, String? name, String? path}) =>
      _service._call(_share(step, person, name, path));
  @override
  Future<void> syncOnce() => _service._call(_once);
  @override
  Future<void> stopOnce() => _service._call(_stopOnce);
}
