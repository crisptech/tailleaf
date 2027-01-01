// Times links and tags with 10,000 notes, without a window and without files of notes:
//   flutter build windows --release -t bench/link_speed.dart
// Start the exe with TAILLEAF_OFFSCREEN=1. Writes one line of JSON to TAILLEAF_BENCH_OUT.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/widgets.dart' show WidgetsFlutterBinding;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:tailleaf/app/notes_model.dart';
import 'package:tailleaf/vault/note_file.dart';
import 'package:tailleaf/vault/note_index.dart';
import 'package:tailleaf/vault/note_links.dart';
import 'package:tailleaf/vault/vault.dart';

import '../test/app/direct_store.dart';
import 'note_generator.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const count = 10000;
  final random = Random(3);
  final temp = Directory.systemTemp.createTempSync('tailleaf-bench-');
  final file = File(p.join(temp.path, 'index.db'));
  final result = <String, Object>{'notes': count};

  Future<void> time(String name, int runs, Object? Function(int i) work) async {
    final times = <double>[];
    for (var i = 0; i < runs; i++) {
      final watch = Stopwatch()..start();
      final done = work(i);
      if (done is Future) await done;
      times.add(watch.elapsedMicroseconds / 1000);
    }
    times.sort();
    final p50 = times[times.length ~/ 2], p95 = times[(times.length * 0.95).ceil() - 1];
    result[name] = {'runs': runs, 'p50_ms': p50, 'p95_ms': p95};
  }

  final words = generateNote(bytes: 30000)
      .split(RegExp(r'[^A-Za-z]+'))
      .where((word) => word.length > 3)
      .toSet()
      .toList();
  // 300 tags, with the same beginnings.
  final tags = {
    for (var i = 0; i < 300; i++) '${words[i % words.length]}${'abc'[i ~/ words.length % 3]}',
  }.toList();
  String some(int n) => [for (; n > 0; n--) words[random.nextInt(words.length)]].join(' ');
  final titles = [for (var i = 0; i < count; i++) '${some(3)} $i'];
  final bodies = [for (var i = 0; i < 50; i++) generateNote(bytes: 2000, seed: i)];
  var index = NoteIndex.open(file);
  index.transaction(() {
    for (final (i, title) in titles.indexed) {
      // One note that everything links to, and three links and two tags in each.
      final body =
          '# $title\n${bodies[i % bodies.length]}\n[[${titles[0]}]] '
          '[[${titles[random.nextInt(count)]}]] [[${some(2)}|x]] '
          '#${tags[random.nextInt(tags.length)]} #${tags[random.nextInt(20)]}/part';
      final (title: found, :snippet) = describe(body, title);
      index.put(
        path: '$title.md',
        title: found,
        snippet: snippet,
        modified: i,
        size: body.length,
        hash: '$i',
        body: body,
      );
    }
  });
  index.close();

  await time('index from 0.9.0', 3, (_) {
    sqlite3.open(file.path)
      ..execute('DROP TABLE links; DROP TABLE tags; DROP TABLE names; PRAGMA user_version = 5')
      ..close();
    NoteIndex.open(file).close();
    return null;
  });
  index = NoteIndex.open(file);
  await time('linked from', 200, (i) => index.linkedFrom('${titles[i * 37 + 1]}.md'));
  await time('linked from, all 9,999', 10, (_) => index.linkedFrom('${titles[0]}.md'));
  await time('all tags', 50, (_) => index.tags());
  await time('notes with a tag', 200, (i) => index.search('#${tags[i % tags.length]} '));
  await time('with a word (as 0.9.0)', 100, (i) => index.search(words[i % words.length]));
  await time(
    'with a tag and a word',
    200,
    (i) => index.search('#${tags[i % 20]} ${words[i % words.length]}'),
  );
  index.close();

  // The folder is empty, so the files are never looked at.
  final model = NotesModel(
    DirectStore(Vault(Directory(p.join(temp.path, 'notes'))..createSync(), file)),
  );
  await model.reload();
  if (model.notes.length != count) throw StateError('${model.notes.length} notes');
  final typed = [
    for (var i = 0; i < 40; i++)
      for (var n = 0; n <= 12; n++) titles[i].substring(0, n),
  ];
  await time(
    'suggested notes, per key',
    typed.length,
    (i) => model.suggest(LinkKind.note, typed[i]),
  );
  await time(
    'suggested tags, per key',
    200,
    (i) => model.suggest(LinkKind.tag, tags[i % tags.length].substring(0, 2)),
  );
  await time('where a link leads', 200, (i) => model.knows(titles[i]));
  model.dispose();
  await model.stopped;
  temp.deleteSync(recursive: true);
  File(Platform.environment['TAILLEAF_BENCH_OUT']!)
      .writeAsStringSync('${jsonEncode(result)}\n', mode: FileMode.append);
  exit(0);
}
