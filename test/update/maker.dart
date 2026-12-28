import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/update/update_offer.dart';

/// Signs updates like tool/SignUpdate.java, with a small key made for the test.
class Maker {
  Maker(int seed) {
    final random = Random(seed);
    final e = BigInt.from(65537);
    while (true) {
      final a = _prime(random), b = _prime(random);
      _modulus = a * b;
      final phi = (a - BigInt.one) * (b - BigInt.one);
      if (_modulus.bitLength == 1024 && phi.gcd(e) == BigInt.one) {
        _secret = e.modInverse(phi);
        return;
      }
    }
  }

  late final BigInt _modulus, _secret;

  String get key => _modulus.toRadixString(16).padLeft(256, '0');

  static BigInt _prime(Random random) {
    while (true) {
      var n = BigInt.one;
      for (var i = 1; i < 512; i++) {
        n = (n << 1) | BigInt.from(i == 511 || i == 1 || random.nextBool() ? 1 : 0);
      }
      if ([2, 3, 5, 7, 11, 13].every((a) =>
          BigInt.from(a).modPow(n - BigInt.one, n) == BigInt.one)) {
        return n;
      }
    }
  }

  String sign(String values) {
    final block = signatureBlock(UpdateOffer.signedPart(values), 128);
    final number =
        BigInt.parse([for (final b in block) b.toRadixString(16).padLeft(2, '0')].join(), radix: 16);
    final text = number.modPow(_secret, _modulus).toRadixString(16).padLeft(256, '0');
    final signature = [
      for (var i = 0; i < 256; i += 2) int.parse(text.substring(i, i + 2), radix: 16),
    ];
    return '$values\n${base64Encode(signature)}\n';
  }

  String values(int build, Map<String, (String, List<int>)> files) => jsonEncode({
        'app': 'tailleaf',
        'version': '0.$build.0',
        'build': build,
        'files': {
          for (final MapEntry(key: platform, value: (name, bytes)) in files.entries)
            platform: {'name': name, 'size': bytes.length, 'sha256': '${sha256.convert(bytes)}'},
        },
      });

  /// Puts a release into [folder], the way tool/release.ps1 does.
  void release(Directory folder, int build, Map<String, (String, List<int>)> files) {
    folder.createSync(recursive: true);
    for (final (name, bytes) in files.values) {
      File(p.join(folder.path, name)).writeAsBytesSync(bytes);
    }
    File(p.join(folder.path, UpdateOffer.fileName))
        .writeAsStringSync(sign(values(build, files)), flush: true);
  }
}
