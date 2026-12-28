// Times the notes folder without a window:
//   dart run bench/vault_speed.dart <folder with notes> <output file> [passphrase]
// The folder comes from bench/make_notes.dart. Only a scratch folder is touched.
import 'dart:convert';
import 'dart:io';

import 'package:tailleaf/vault/key_file.dart';
import 'package:tailleaf/vault/vault.dart';

void main(List<String> args) {
  final index = File('${args[0]}/.tailleaf/speed.db');
  for (final suffix in ['', '-wal', '-shm']) {
    final old = File('${index.path}$suffix');
    if (old.existsSync()) old.deleteSync();
  }
  VaultKeys? keys;
  if (args.length > 2) {
    final sodium = loadSodium();
    keys = VaultKeys(sodium, KeyFile.read(File('${args[0]}/${KeyFile.name}'))!.unlock(sodium, args[2]));
  }
  final vault = Vault(Directory(args[0]), index, keys: keys);
  final result = <String, Object>{'encrypted': vault.isSealed};

  void time(String name, int runs, void Function(int i) work) {
    final times = <double>[];
    for (var i = 0; i < runs; i++) {
      final watch = Stopwatch()..start();
      work(i);
      times.add(watch.elapsedMicroseconds / 1000);
    }
    times.sort();
    final p50 = times[times.length ~/ 2], p95 = times[(times.length * 0.95).ceil() - 1];
    result[name] = {'runs': runs, 'p50_ms': p50, 'p95_ms': p95};
    stdout.writeln('${name.padRight(22)} median ${p50.toStringAsFixed(2)} ms, '
        '95th percentile ${p95.toStringAsFixed(2)} ms, $runs runs');
  }

  time('first index', 1, (_) => vault.refresh());
  final notes = vault.list();
  result['notes'] = notes.length;
  stdout.writeln('${notes.length} notes');
  time('look for changes', 10, (_) => vault.refresh());
  time('list', 20, (_) => vault.list());
  // Everything a person types on the way to a search, letter by letter.
  const typed = ['river', 'copper bridge', 'quiet morning letter', 'zebra', 'mea', 'valley engine'];
  final queries = [
    for (final text in typed)
      for (var i = 1; i <= text.length; i++) text.substring(0, i),
  ];
  var found = 0;
  time('search, per letter', queries.length * 5,
      (i) => found += vault.search(queries[i % queries.length]).length);
  if (found == 0) throw StateError('nothing found');
  time('open a note', 100, (i) => vault.open(notes[i * notes.length ~/ 100].path));
  var note = vault.create('# Speed test');
  time('save a note', 100, (i) => note = vault.save(note, '# Speed test\n\nversion $i').note);
  vault.files.remove(note.path);
  vault.close();
  File(args[1]).writeAsStringSync('${jsonEncode(result)}\n', mode: FileMode.append);
}
