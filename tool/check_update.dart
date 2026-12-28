/// Checks an update the way installed apps do, before it is released:
///
///   dart run tool/check_update.dart dist
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/update/update_offer.dart';
import 'package:tailleaf/update/version.dart';

Future<void> main(List<String> args) async {
  final offer = UpdateOffer.read(File(p.join(args[0], UpdateOffer.fileName)).readAsStringSync());
  if (offer == null) return _wrong('The signature does not fit the key in lib/update/key.dart.');
  if (offer.version != appVersion || offer.build != appBuild) {
    return _wrong('It says ${offer.version}, the app says $appVersion.');
  }
  for (final MapEntry(key: platform, value: file) in offer.files.entries) {
    final real = File(p.join(args[0], file.name));
    if (real.lengthSync() != file.size ||
        '${await sha256.bind(real.openRead()).first}' != file.hash) {
      return _wrong('${file.name} is not the file that was signed.');
    }
    // ignore: avoid_print
    print('Update ${offer.version} for $platform: signature and file are right.');
  }
}

void _wrong(String why) {
  stderr.writeln(why);
  exitCode = 1;
}
