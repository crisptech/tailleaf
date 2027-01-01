part of 'vault_service.dart';

/// Which private folder to open, and what the letters in it say about this device.
class BoxSetup {
  const BoxSetup({
    required this.home,
    required this.ids,
    required this.name,
    required this.mobile,
  });

  /// Where the private folders are.
  final String home;

  /// Those with the word that was typed. The secret decides which of them it is.
  final List<String> ids;
  final String name;
  final bool mobile;
}

/// An open private folder in an isolate of its own. The other notes, and sync, go on
/// beside it.
class BoxService extends VaultService implements PrivateStore {
  BoxService._(Isolate isolate, SendPort commands, ReceivePort replies, this.box)
      : super._(isolate, commands, replies, false, true);

  /// Throws [WrongSecret] if none of the folders opens.
  static Future<BoxService> start(BoxSetup setup, {String? secret, KeptKey? key}) async {
    final (isolate, (commands, _, box), replies) = await VaultService._spawn(
        (VaultPlace(root: setup.home, index: ''), secret, key, null, setup));
    return BoxService._(isolate, commands, replies, box!);
  }

  /// The folders called [word], usually none. It takes the same work either way.
  static Future<List<String>> find(String home, String word) =>
      Isolate.run(() => Boxes(Directory(home)).find(loadSodium(), word));

  /// Makes a folder. Returns the recovery key.
  static Future<String> make(String home, String word, String passphrase) =>
      _guarded(() => Boxes(Directory(home)).make(loadSodium(), word, passphrase).$2);

  /// Returns the new recovery key. Without [word] it stays the same.
  static Future<String> change(
          String home, String id, String secret, String passphrase, String? word) =>
      _guarded(() =>
          Boxes(Directory(home)).change(loadSodium(), id, secret, passphrase, word: word));

  /// The key itself, to be kept behind a fingerprint.
  static Future<KeptKey> keyOf(String home, String id, String secret) => _guarded(() =>
      (Boxes(Directory(home)).key(id) ??
              (throw const VaultException('The key of this folder is missing.')))
          .keep(loadSodium(), secret));

  static Future<T> _guarded<T>(T Function() work) => Isolate.run(() {
        try {
          return work();
        } on FileSystemException catch (e) {
          // Without the name of the file, which nobody needs to see.
          throw VaultException(
              'A file could not be read or written: ${e.osError?.message ?? e.message}');
        }
      });

  @override
  final String box;

  final _written = StreamController<void>.broadcast();

  @override
  Stream<void> get written => _written.stream;

  static void _read(Letters letters) => letters.read();
  static String Function(Letters) _moveIn(MovingNote note) =>
      (letters) => letters.moveIn(note.path, note.bytes, note.modified, note.pictures);

  @override
  Future<void> readLetters() => _call(_read);
  @override
  Future<String> moveIn(MovingNote note) => _call(_moveIn(note));

  @override
  Future<void> stop() async {
    await super.stop();
    await _written.close();
  }

  /// Tries the secret on each of the folders.
  static (Vault, String, LetterKeys) _open(BoxSetup setup, String? secret, KeptKey? key) {
    final sodium = loadSodium();
    final boxes = Boxes(Directory(setup.home));
    WrongSecret? wrong;
    for (final id in setup.ids) {
      final file = boxes.key(id);
      if (file == null) continue;
      final SecureKey data;
      try {
        data = key == null ? file.unlock(sodium, secret!) : file.unlockKept(sodium, key);
      } on WrongSecret catch (e) {
        wrong = e;
        continue;
      }
      try {
        final place = boxes.place(id);
        // A locked device only has the key file and letters.
        place.sealedFolder.createSync(recursive: true);
        final vault = Vault(Directory(place.root), File(VaultPlace.sealed(place.index)),
            keys: VaultKeys(sodium, data))
          ..refresh();
        return (vault, id, LetterKeys(sodium, data));
      } finally {
        data.dispose();
      }
    }
    throw wrong ?? const VaultException('This folder cannot be opened.');
  }
}
