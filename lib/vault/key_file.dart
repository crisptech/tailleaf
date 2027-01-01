import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:sodium/sodium_sumo.dart';

import 'note_file.dart';
import 'vault.dart' show VaultException;

/// The notes are encrypted, and nobody said how to open them.
class VaultLocked extends VaultException {
  const VaultLocked() : super('Your notes are locked.');
}

class WrongSecret extends VaultException {
  const WrongSecret()
      : super('That is not the passphrase, and not the recovery key of these notes.');
}

/// The key of the notes itself, for a phone that keeps it behind a fingerprint.
class KeptKey {
  const KeptKey(this.bytes, this.file);

  final Uint8List bytes;

  /// The [KeyFile.id] it belongs to. With another one it opens nothing.
  final String file;
}

/// On the devices this app is for, it is there at once.
SodiumSumo loadSodium() => SodiumSumoInit.init() as SodiumSumo;

/// What opens an encrypted vault. All of it comes from one random key.
class VaultKeys {
  VaultKeys(this.sodium, SecureKey data) {
    SecureKey part(int number) => sodium.crypto.kdf.deriveFromKey(
        masterKey: data, context: 'tailleaf', subkeyId: BigInt.from(number), subkeyLen: 32);
    notes = part(1);
    names = part(2);
    String hex(SecureKey key) {
      final text = [
        for (final byte in key.extractBytes()) byte.toRadixString(16).padLeft(2, '0'),
      ].join();
      key.dispose();
      return text;
    }

    index = hex(part(3));
    book = hex(part(4));
  }

  final SodiumSumo sodium;

  /// Encrypts the notes, and makes the names of their files.
  late final SecureKey notes, names;

  /// Of the two databases, in hexadecimal.
  late final String index, book;

  void dispose() {
    notes.dispose();
    names.dispose();
  }
}

/// The file `Tailleaf.key` in the notes folder.
///
/// It holds the random key of the notes twice: locked with the passphrase, and
/// locked with the recovery key. Without one of the two nothing opens it, and
/// without this file neither of them opens the notes.
class KeyFile {
  KeyFile._(this._values);

  final Map<String, Object?> _values;

  static const name = 'Tailleaf.key';

  /// A phone has less memory to spare than a computer. Tests take less time.
  static int memory = Platform.isAndroid ? 128 << 20 : 256 << 20;
  static const _rounds = 3;

  /// More than this in a file is a mistake or meant badly.
  static const _mostMemory = 1 << 30, _mostRounds = 20;

  static const shortest = 8;

  /// Of a passphrase that is only digits, where that is allowed.
  static const shortestPin = 6;

  /// Null if [file] is missing or damaged.
  static KeyFile? read(File file) {
    try {
      return from(jsonDecode(file.readAsStringSync()));
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// The same for what was in such a file.
  static KeyFile? from(Object? values) => switch (values) {
        {
          'tailleaf': 1,
          'memory': final int memory,
          'rounds': final int rounds,
          'salt': String _,
          'passphrase': String _,
          'recovery': String _,
        }
            when memory <= _mostMemory && rounds <= _mostRounds =>
          KeyFile._((values as Map).cast<String, Object?>()),
        _ => null,
      };

  Object? operator [](String name) => _values[name];
  Map<String, Object?> toJson() => {..._values};

  /// With more in it. Older versions keep what they do not know.
  KeyFile adding(Map<String, Object?> more) => KeyFile._({..._values, ...more});

  void write(File file) {
    file.parent.createSync(recursive: true);
    writeAtomically(file, utf8.encode(jsonEncode(_values)));
  }

  bool isSameAs(KeyFile? other) => other != null && jsonEncode(_values) == jsonEncode(other._values);

  /// Turning encryption on was not finished: readable files may still be there.
  bool get isClearing => _values['clearing'] == true;

  KeyFile clearing(bool value) {
    final values = {..._values}..remove('clearing');
    if (value) values['clearing'] = true;
    return KeyFile._(values);
  }

  /// Another one after each change of the passphrase.
  String get id =>
      sha256.convert(utf8.encode('${_values['passphrase']} ${_values['recovery']}')).toString();

  /// The key of the notes, to be kept somewhere safe. [secret] as for [unlock].
  KeptKey keep(SodiumSumo sodium, String secret) {
    final data = unlock(sodium, secret);
    try {
      return KeptKey(data.extractBytes(), id);
    } finally {
      data.dispose();
    }
  }

  /// The other way round. Clears [kept].
  SecureKey unlockKept(SodiumSumo sodium, KeptKey kept) {
    if (kept.file != id || kept.bytes.length != 32) throw const WrongSecret();
    final data = SecureKey.fromList(sodium, kept.bytes);
    kept.bytes.fillRange(0, kept.bytes.length, 0);
    return data;
  }

  /// What is wrong with a new [passphrase], or null.
  static String? problemWith(String passphrase, {bool pin = false}) {
    if (pin && RegExp(r'^\d+$').hasMatch(passphrase)) {
      return passphrase.length < shortestPin ? 'A PIN needs at least $shortestPin digits.' : null;
    }
    return passphrase.length < shortest
        ? 'The passphrase needs at least $shortest characters.'
        : null;
  }

  /// Locks [data] with [passphrase] and with a new recovery key. With [pin] a few
  /// digits are enough. [memory] is for a key that other devices open as well.
  static (KeyFile, String recovery) lock(SodiumSumo sodium, SecureKey data, String passphrase,
      {bool pin = false, int? memory}) {
    memory ??= KeyFile.memory;
    if (problemWith(passphrase, pin: pin) case final problem?) throw VaultException(problem);
    final letters = [
      for (final byte in sodium.randombytes.buf(_recoveryLength)) _letters[byte & 31],
    ].join();
    final salt = sodium.randombytes.buf(sodium.crypto.pwhash.saltBytes);
    final slow = _slowKey(sodium, passphrase, salt, _rounds, memory);
    final fast = _fastKey(sodium, letters);
    try {
      return (
        KeyFile._({
          'tailleaf': 1,
          'about': 'Your notes cannot be opened without this file. Keep it with them.',
          'memory': memory,
          'rounds': _rounds,
          'salt': base64Encode(salt),
          'passphrase': _wrap(sodium, data, slow, 'passphrase'),
          'recovery': _wrap(sodium, data, fast, 'recovery'),
        }),
        groupRecovery(letters),
      );
    } finally {
      slow.dispose();
      fast.dispose();
    }
  }

  /// The key of the notes. [secret] is the passphrase or the recovery key.
  SecureKey unlock(SodiumSumo sodium, String secret) {
    final letters = _clean(secret);
    if (letters.length == _recoveryLength) {
      final fast = _fastKey(sodium, letters);
      final data = _unwrap(sodium, fast, 'recovery');
      fast.dispose();
      if (data != null) return data;
    }
    final slow = _slowKey(sodium, secret, base64Decode(_values['salt']! as String),
        _values['rounds']! as int, _values['memory']! as int);
    final data = _unwrap(sodium, slow, 'passphrase');
    slow.dispose();
    return data ?? (throw const WrongSecret());
  }

  static SecureKey _slowKey(
          SodiumSumo sodium, String passphrase, Uint8List salt, int rounds, int memory) =>
      sodium.crypto.pwhash.callStr(
        outLen: 32,
        password: passphrase,
        salt: salt,
        opsLimit: rounds,
        memLimit: memory,
        alg: CryptoPwhashAlgorithm.argon2id13,
      );

  /// The recovery key is random and long, so it needs no slow work.
  static SecureKey _fastKey(SodiumSumo sodium, String letters) => SecureKey.fromList(
      sodium,
      sodium.crypto.genericHash(
        message: utf8.encode('Tailleaf recovery $letters'),
        outLen: 32,
      ));

  static String _wrap(SodiumSumo sodium, SecureKey data, SecureKey key, String kind) {
    final aead = sodium.crypto.aeadXChaCha20Poly1305IETF;
    final nonce = sodium.randombytes.buf(aead.nonceBytes);
    final locked = data.runUnlockedSync((bytes) => aead.encrypt(
        message: bytes, nonce: nonce, key: key, additionalData: utf8.encode('Tailleaf 1 $kind')));
    return base64Encode([...nonce, ...locked]);
  }

  SecureKey? _unwrap(SodiumSumo sodium, SecureKey key, String kind) {
    final aead = sodium.crypto.aeadXChaCha20Poly1305IETF;
    try {
      final all = base64Decode(_values[kind]! as String);
      final bytes = aead.decrypt(
        cipherText: Uint8List.sublistView(all, aead.nonceBytes),
        nonce: Uint8List.sublistView(all, 0, aead.nonceBytes),
        key: key,
        additionalData: utf8.encode('Tailleaf 1 $kind'),
      );
      final data = SecureKey.fromList(sodium, bytes);
      bytes.fillRange(0, bytes.length, 0);
      return data;
    } on SodiumException {
      return null;
    }
  }

  // ----------------------------------------------------------- recovery key

  /// 32 letters of 5 bits each.
  static const _recoveryLength = 32;

  /// Without I, L, O and U, which are easily read as something else.
  static const _letters = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

  static String _clean(String text) => text
      .toUpperCase()
      .replaceAll('O', '0')
      .replaceAll(RegExp('[IL]'), '1')
      .replaceAll(RegExp(r'[\s-]'), '');

  static String groupRecovery(String letters) =>
      [for (var i = 0; i < letters.length; i += 4) letters.substring(i, i + 4)].join('-');
}

/// Where a vault and the things that belong to it are. Can be sent to another
/// isolate.
class VaultPlace {
  const VaultPlace({required this.root, required this.index, this.book, this.keyCopy});

  final String root;

  /// The two databases while the notes are not encrypted.
  final String index;
  final String? book;

  /// A second copy of the key file, outside the notes folder.
  final String? keyCopy;

  static String sealed(String database) => '${p.withoutExtension(database)}.sealed.db';

  File get key => File(p.join(root, KeyFile.name));

  /// The key file of a vault that is not completely encrypted yet.
  File get newKey => File(p.join(root, '${KeyFile.name}.new'));

  Directory get sealedFolder => Directory(p.join(root, 'Encrypted'));

  /// The key file, or its copy if that is all there is. Null if the notes are not
  /// encrypted.
  KeyFile? readKey() {
    final here = KeyFile.read(key);
    if (here != null) return here;
    final copy = keyCopy == null ? null : KeyFile.read(File(keyCopy!));
    if (copy != null && hasSealedFiles) return copy;
    // A key that is not in use yet does not count: the readable notes do.
    if (newKey.existsSync() || !hasSealedFiles) return null;
    throw const VaultException('These notes are encrypted, and the file ${KeyFile.name} is '
        'missing or damaged. Put it back into the notes folder from a backup.');
  }

  /// False if nothing here was ever encrypted, which is quick to tell.
  bool get isTouchedByEncryption =>
      key.existsSync() ||
      newKey.existsSync() ||
      sealedFolder.existsSync() ||
      Directory(p.join(root, '.plain-new')).existsSync() ||
      Directory(p.join(root, '.plain-ready')).existsSync() ||
      (keyCopy != null && File(keyCopy!).existsSync());

  /// Makes the key file and its copy the same again. Only call this with [file],
  /// the one that just opened the notes.
  void mendKey(KeyFile file) {
    for (final copy in [key, if (keyCopy case final copy?) File(copy)]) {
      if (!file.isSameAs(KeyFile.read(copy))) file.write(copy);
    }
  }

  bool get hasSealedFiles =>
      sealedFolder.existsSync() &&
      sealedFolder.listSync(recursive: true).any((entry) => entry is File);

  void writeKey(KeyFile file) {
    file.write(key);
    if (keyCopy != null) file.write(File(keyCopy!));
  }
}
