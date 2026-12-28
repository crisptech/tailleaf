/// Encrypts a folder of test notes the way the app does, to measure it, or makes
/// it readable again, or shows a fingerprint of what is in it:
///
///   dart run bench/encrypt_folder.dart FOLDER PASSPHRASE [on|off|show]
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/vault/key_file.dart';
import 'package:tailleaf/vault/vault_service.dart';

Future<void> main(List<String> args) async {
  final [folder, passphrase, ...rest] = args;
  final data = Directory(p.join(folder, '.tailleaf'))..createSync(recursive: true);
  // The app names its files after the folder.
  final id = sha256.convert(p.canonicalize(folder).codeUnits).toString().substring(0, 12);
  final place = VaultPlace(
    root: folder,
    index: p.join(data.path, 'index-$id.db'),
    book: p.join(data.path, 'sync-$id.db'),
    keyCopy: p.join(data.path, 'key-$id.json'),
  );
  final watch = Stopwatch()..start();
  var notes = 0;
  void count(int done, int all) => notes = all;
  switch (rest.firstOrNull ?? 'on') {
    case 'on':
      await VaultService.encrypt(place, passphrase, onProgress: count);
      stdout.writeln('$notes notes encrypted in ${watch.elapsedMilliseconds} ms');
    case 'off':
      await VaultService.decrypt(place, passphrase, onProgress: count);
      stdout.writeln('$notes notes readable again in ${watch.elapsedMilliseconds} ms');
    case 'show':
      // As the app does: first without the passphrase.
      Future<VaultService> start([String? secret]) => VaultService.start(
          root: folder, indexFile: place.index, keyCopy: place.keyCopy, secret: secret);
      VaultService vault;
      try {
        vault = await start();
      } on VaultLocked {
        vault = await start(passphrase);
      }
      await vault.refresh();
      final list = await vault.list();
      stdout.writeln('ready in ${watch.elapsedMilliseconds} ms');
      final all = [
        for (final note in list)
          '${note.path} ${sha256.convert(utf8.encode((await vault.open(note.path)).content.text))}',
      ]..sort();
      stdout.writeln('${vault.isSealed ? 'encrypted' : 'readable'} ${all.length} notes '
          '${sha256.convert(utf8.encode(all.join('\n')))}');
      await vault.stop();
  }
}
