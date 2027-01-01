import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;

import '../vault/key_file.dart';
import '../vault/note_file.dart';
import '../vault/vault.dart' show VaultException;
import 'device.dart' as device;

/// Opens encrypted notes with a fingerprint, on phones.
///
/// The key of the notes is kept in a file of the app, encrypted by the phone with a
/// key that it only uses for an accepted fingerprint. The passphrase is never kept,
/// and it always works too, so losing any of this loses no note.
class Fingerprint {
  Fingerprint(this._place, {this.name = 'notes', this.now = DateTime.now});

  final File Function() _place;

  /// Of the key that the phone keeps. Different notes have different ones.
  final String name;
  final DateTime Function() now;

  /// After this long the passphrase is needed again, so that nobody forgets it.
  static const rest = Duration(days: 14);

  /// Read anew each time: the folder of the notes can change.
  ({Uint8List kept, String file, DateTime typed})? get _saved {
    try {
      final values = jsonDecode(_place().readAsStringSync());
      if (values
          case {'kept': final String kept, 'file': final String file, 'typed': final int typed}) {
        return (
          kept: base64Decode(kept),
          file: file,
          typed: DateTime.fromMillisecondsSinceEpoch(typed),
        );
      }
    } on FileSystemException {
      // It is not switched on.
    } on FormatException {
      // Damaged, so the passphrase is needed.
    }
    return null;
  }

  void _save(Uint8List kept, String file) {
    _place().parent.createSync(recursive: true);
    writeAtomically(
      _place(),
      utf8.encode(jsonEncode({
        'kept': base64Encode(kept),
        'file': file,
        'typed': now().millisecondsSinceEpoch,
      })),
    );
  }

  bool get isOn => _saved != null;

  /// The two weeks are over, or somebody changed the clock.
  bool get isDue => clockWentBack || switch (_saved) {
        null => false,
        (:final typed, kept: _, file: _) => now().difference(typed) >= rest,
      };

  /// The passphrase was typed in the future, going by the clock of the device.
  bool get clockWentBack => switch (_saved) {
        null => false,
        (:final typed, kept: _, file: _) => typed.difference(now()) > const Duration(days: 1),
      };

  /// Asks for a finger and keeps [key].
  Future<void> turnOn(KeptKey key) async {
    try {
      _save(await device.keepBehindFingerprint(name, key.bytes), key.file);
    } on PlatformException catch (e) {
      throw VaultException(switch (e.code) {
        'cancelled' => 'No fingerprint was given, so nothing was changed.',
        'blocked' => 'Android has blocked the fingerprint for now. Try again later.',
        _ => 'This phone could not keep the key, so nothing was changed.',
      });
    } on FileSystemException {
      throw const VaultException('The key could not be saved, so nothing was changed.');
    } finally {
      key.bytes.fillRange(0, key.bytes.length, 0);
    }
  }

  Future<void> turnOff() async {
    try {
      if (_place().existsSync()) _place().deleteSync();
    } on FileSystemException {
      // Without the key of the phone it opens nothing.
    }
    await device.forgetFingerprintKey(name);
  }

  /// Asks for a finger. Null if the owner took the question away. Throws a
  /// [VaultException] that says what to do.
  Future<KeptKey?> open() async {
    final saved = _saved;
    if (saved == null) return null;
    try {
      return KeptKey(await device.openWithFingerprint(name, saved.kept), saved.file);
    } on PlatformException catch (e) {
      switch (e.code) {
        case 'cancelled':
          return null;
        case 'blocked':
          throw const VaultException(
              'Android has blocked the fingerprint for now. Type your passphrase.');
        case 'gone':
          await turnOff();
          throw const VaultException('The fingerprints on this phone have changed. Type your '
              'passphrase, then turn the fingerprint on again in the settings.');
        default:
          throw const VaultException(
              'The fingerprint did not work. Try it again, or type your passphrase.');
      }
    }
  }

  /// Why the fingerprint cannot open the notes now, if it is on.
  String? get hint => clockWentBack
      ? 'The clock of this phone was set back. Type your passphrase once, and the '
          'fingerprint works again.'
      : isDue
          ? 'You have not typed your passphrase for two weeks. Type it once, and the '
              'fingerprint works again.'
          : null;

  /// The passphrase was typed and was right. [file] is the key file it opened.
  void typed(String? file) {
    final saved = _saved;
    if (saved == null || file == null) return;
    try {
      _save(saved.kept, file);
    } on FileSystemException {
      // Then it is asked for again sooner.
    }
  }
}
