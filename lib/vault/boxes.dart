import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:sodium/sodium_sumo.dart';

import 'key_file.dart';
import 'note_file.dart';
import 'vault.dart' show VaultException;

/// The private folders of this device.
///
/// Each is an encrypted vault of its own in the app data, with letters beside it for
/// the other devices. What it is called is a secret word, of which only a hash is kept.
/// Nothing here says to whom a folder belongs or what is in it, and nothing that the
/// app shows depends on whether there is one.
class Boxes {
  Boxes(this.home);

  final Directory home;

  static final _id = RegExp(r'^[0-9a-f]{32}$');

  /// A box is called after the key that proves its letters, so nobody else can make a
  /// letter or a key file for it.
  static String idOf(Uint8List check) => sha256.convert(check).toString().substring(0, 32);

  static bool isId(String id) => _id.hasMatch(id);

  Directory folder(String id) => Directory(p.join(home.path, id));
  File keyFile(String id) => File(p.join(home.path, id, KeyFile.name));

  List<String> all() => [
        if (home.existsSync())
          for (final entry in home.listSync(followLinks: false))
            if (entry is Directory && isId(p.basename(entry.path))) p.basename(entry.path),
      ]..sort();

  VaultPlace place(String id) => VaultPlace(
        root: folder(id).path,
        index: p.join(home.path, id, 'index.db'),
        book: p.join(home.path, id, 'sync.db'),
      );

  KeyFile? key(String id) => KeyFile.read(keyFile(id));

  // ---------------------------------------------------------------- the word

  static const shortestWord = 4;

  static String _clean(String word) => word.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static String? problemWith(String word) => _clean(word).length < shortestWord
      ? 'The secret word needs at least $shortestWord letters.'
      : null;

  /// Less in tests.
  static int wordMemory = 64 << 20;

  /// The slow part, which is the same for all boxes. So looking for a word takes as
  /// long whether there are none or three.
  static Uint8List _slow(SodiumSumo sodium, String word) {
    final key = sodium.crypto.pwhash.callStr(
      outLen: 32,
      password: _clean(word),
      salt: Uint8List.fromList(
          sha256.convert(utf8.encode('Tailleaf word')).bytes.sublist(0, sodium.crypto.pwhash.saltBytes)),
      opsLimit: 2,
      memLimit: wordMemory,
      alg: CryptoPwhashAlgorithm.argon2id13,
    );
    final bytes = key.extractBytes();
    key.dispose();
    return bytes;
  }

  static String _hash(Uint8List slow, String salt) =>
      sha256.convert([...utf8.encode(salt), ...slow]).toString();

  /// The boxes called [word], usually none.
  List<String> find(SodiumSumo sodium, String word) {
    final slow = _slow(sodium, word);
    return [
      for (final id in all())
        if (key(id)?['word'] case {'salt': final String salt, 'hash': final String hash}
            when _hash(slow, salt) == hash)
          id,
    ];
  }

  // ------------------------------------------------------------ the key file

  /// Another device opens it too, and a phone has less memory to spare.
  static int get _memory => KeyFile.memory < 128 << 20 ? KeyFile.memory : 128 << 20;

  static Uint8List _toSign(Map<String, Object?> values) => utf8.encode(jsonEncode({
        for (final name in values.keys.toList()..sort())
          if (name != 'signed') name: values[name],
      }));

  static KeyFile _signed(LetterKeys keys, KeyFile file, int changes, Object? word) {
    final next = file.adding({
      'word': word,
      'check': base64Encode(keys.check),
      'changes': changes,
    });
    return next.adding({'signed': base64Encode(keys.sign(_toSign(next.toJson())))});
  }

  static Map<String, String> _wordFor(SodiumSumo sodium, String word) {
    final salt = base64Encode(sodium.randombytes.buf(16));
    return {'salt': salt, 'hash': _hash(_slow(sodium, word), salt)};
  }

  /// The public key in [file], if the box [id] really made it.
  static Uint8List? checkOf(SodiumSumo sodium, String id, KeyFile file) {
    try {
      final check = base64Decode(file['check']! as String);
      final signed = base64Decode(file['signed']! as String);
      if (idOf(check) != id || file['changes'] is! int) return null;
      if (check.length != sodium.crypto.sign.publicKeyBytes ||
          signed.length != sodium.crypto.sign.bytes) {
        return null;
      }
      return sodium.crypto.sign.verifyDetached(
              message: _toSign(file.toJson()), signature: signed, publicKey: check)
          ? check
          : null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// Whether [next] replaces [old]: the one changed more often, on all devices.
  static bool isNewer(KeyFile next, KeyFile? old) {
    if (old == null) return true;
    final a = next['changes']! as int, b = old['changes']! as int;
    return a == b ? next.id.compareTo(old.id) > 0 : a > b;
  }

  /// Makes an empty one. Returns its id and the recovery key.
  (String, String) make(SodiumSumo sodium, String word, String passphrase) {
    if (problemWith(word) ?? KeyFile.problemWith(passphrase, pin: true) case final problem?) {
      throw VaultException(problem);
    }
    final data = SecureKey.random(sodium, 32);
    final keys = LetterKeys(sodium, data);
    try {
      final id = idOf(keys.check);
      final (file, recovery) =
          KeyFile.lock(sodium, data, passphrase, pin: true, memory: _memory);
      final folder = this.folder(id);
      try {
        // The key file comes last: without it this is no box.
        place(id).sealedFolder.createSync(recursive: true);
        diskStep();
        final done = _signed(keys, file, 1, _wordFor(sodium, word))..write(keyFile(id));
        _prove(sodium, id, done, passphrase, recovery, data);
      } catch (_) {
        if (folder.existsSync()) folder.deleteSync(recursive: true);
        rethrow;
      }
      return (id, recovery);
    } finally {
      keys.dispose();
      data.dispose();
    }
  }

  void _prove(SodiumSumo sodium, String id, KeyFile file, String passphrase, String recovery,
      SecureKey data) {
    final written = key(id);
    bool opens(String secret) {
      final now = written!.unlock(sodium, secret);
      final same = now == data;
      now.dispose();
      return same;
    }

    if (written == null || !written.isSameAs(file) || !opens(passphrase) || !opens(recovery)) {
      throw const VaultException('The disk did not keep the key as it was written.');
    }
  }

  /// Gives a box another passphrase, and another word if there is one. Returns the new
  /// recovery key.
  String change(SodiumSumo sodium, String id, String secret, String passphrase, {String? word}) {
    final old = key(id);
    if (old == null) throw const VaultException('The key of this folder is missing.');
    if ((word == null ? null : problemWith(word)) ?? KeyFile.problemWith(passphrase, pin: true)
        case final problem?) {
      throw VaultException(problem);
    }
    final data = old.unlock(sodium, secret);
    final keys = LetterKeys(sodium, data);
    try {
      final (file, recovery) =
          KeyFile.lock(sodium, data, passphrase, pin: true, memory: _memory);
      final next = _signed(keys, file, (old['changes']! as int) + 1,
          word == null ? old['word'] : _wordFor(sodium, word))
        ..write(keyFile(id));
      try {
        _prove(sodium, id, next, passphrase, recovery, data);
      } catch (_) {
        old.write(keyFile(id));
        rethrow;
      }
      return recovery;
    } finally {
      keys.dispose();
      data.dispose();
    }
  }
}

/// What makes and opens the letters of one box. Comes from the key of its notes.
class LetterKeys {
  LetterKeys(this.sodium, SecureKey data) {
    SecureKey part(int number) => sodium.crypto.kdf.deriveFromKey(
        masterKey: data, context: 'tailleaf', subkeyId: BigInt.from(number), subkeyLen: 32);
    final seed = part(5);
    final pair = sodium.crypto.sign.seedKeyPair(seed);
    seed.dispose();
    check = pair.publicKey;
    _sign = pair.secretKey;
    content = part(6);
    tags = part(7);
  }

  final SodiumSumo sodium;

  /// Everybody may know it. Proves that a letter was made with these keys.
  late final Uint8List check;
  late final SecureKey _sign;

  /// Encrypts what is in the letters, and makes their names.
  late final SecureKey content, tags;

  Uint8List sign(Uint8List message) =>
      sodium.crypto.sign.detached(message: message, secretKey: _sign);

  void dispose() {
    _sign.dispose();
    content.dispose();
    tags.dispose();
  }
}
