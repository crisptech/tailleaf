import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'key.dart';

/// One file of a new version: the Windows installer or the Android app.
class UpdateFile {
  const UpdateFile(this.name, this.size, this.hash);

  final String name;
  final int size;

  /// SHA-256.
  final String hash;
}

/// Says which version there is and what its files must look like.
///
/// It is a text of two lines: the values, and a signature that only the maker of
/// the app can make. So it does not matter who passes it on.
class UpdateOffer {
  const UpdateOffer._(this.text, this.version, this.build, this.files);

  /// The name of the file that holds it, next to the files it is about.
  static const fileName = 'Tailleaf.update';
  static const _maxLength = 8 << 10;
  static const _maxSize = 500 << 20;

  final String text;
  final String version;
  final int build;

  /// By platform, such as `windows_x64` or `android_arm64`.
  final Map<String, UpdateFile> files;

  /// Null unless [text] is complete and signed with the right key.
  static UpdateOffer? read(String text, {String key = updateKey}) {
    if (text.length > _maxLength) return null;
    try {
      final lines = const LineSplitter().convert(text);
      if (lines.length != 2) return null;
      if (!isSigned(signedPart(lines[0]), base64Decode(lines[1]), key)) return null;
      final values = jsonDecode(lines[0]) as Map<String, Object?>;
      if (values['app'] != 'tailleaf') return null;
      final files = {
        for (final MapEntry(:key, :value) in (values['files']! as Map<String, Object?>).entries)
          key: _file(value! as Map<String, Object?>),
      };
      return UpdateOffer._(text, values['version']! as String, values['build']! as int, files);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  static UpdateFile _file(Map<String, Object?> values) {
    final file = UpdateFile(
        values['name']! as String, values['size']! as int, values['sha256']! as String);
    // It becomes a file name here, so it must not lead anywhere else.
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$').hasMatch(file.name) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(file.hash) ||
        file.size <= 0 ||
        file.size > _maxSize) {
      throw const FormatException();
    }
    return file;
  }

  /// What is signed. The first line keeps signatures for other things apart.
  static List<int> signedPart(String values) => utf8.encode('tailleaf update\n$values');
}

/// What comes before the hash in a signature: "this is SHA-256".
const _sha256Mark = [
  0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, //
  0x05, 0x00, 0x04, 0x20,
];

/// The one block that a right signature of [data] turns into (PKCS #1, v1.5).
Uint8List signatureBlock(List<int> data, int length) {
  final end = [..._sha256Mark, ...sha256.convert(data).bytes];
  return Uint8List.fromList(
      [0, 1, ...List.filled(length - end.length - 3, 0xff), 0, ...end]);
}

/// Whether [signature] was made for [data] with the secret half of [key], an RSA
/// modulus in hex. The whole block is compared, so there is nothing to misread.
bool isSigned(List<int> data, List<int> signature, String key) {
  final length = key.length ~/ 2;
  if (length < 128 || signature.length != length) return false;
  final modulus = BigInt.parse(key, radix: 16);
  final value = BigInt.parse(
      [for (final b in signature) b.toRadixString(16).padLeft(2, '0')].join(),
      radix: 16);
  if (value >= modulus) return false;
  final opened =
      value.modPow(BigInt.from(65537), modulus).toRadixString(16).padLeft(length * 2, '0');
  final wanted =
      [for (final b in signatureBlock(data, length)) b.toRadixString(16).padLeft(2, '0')].join();
  return opened == wanted;
}
