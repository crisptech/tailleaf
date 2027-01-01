import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/sync/sync_book.dart';
import 'package:tailleaf/vault/note_file.dart';
import 'package:tailleaf/vault/picture_name.dart';
import 'package:tailleaf/vault/pictures.dart';

import '../vault/fake_pictures.dart';
import 'devices.dart';

/// The important one: anything happens in any order, connections break at any
/// moment, apps restart, and still nothing that was written is lost.
///
/// More: `flutter test --dart-define=ROUNDS=100 --dart-define=SEED=1`.
Future<void> randomSteps(int count, {int seed = const int.fromEnvironment('SEED')}) async {
  final random = Random(seed + 5);
  idSource = Random(seed + 6);
  final home = Directory.systemTemp.createTempSync('tailleaf-test-');
  addTearDown(() => home.deleteSync(recursive: true));
  const rounds = int.fromEnvironment('ROUNDS', defaultValue: 10);
  final words = RegExp(r'w\d+');
  Iterable<String> of(String text) => words.allMatches(text).map((m) => m[0]!);
  var next = 0, edits = 0, cuts = 0, both = 0, shown = 0;
  for (var round = 0; round < rounds; round++) {
    final all = [
      for (var i = 0; i < count; i++)
        Dev('D$round-$i', Directory(p.join(home.path, 'D$round-$i'))..createSync()),
    ];
    // Words that someone wrote and nobody took out again.
    final must = <String>{};
    String word() {
      must.add('w$next');
      final now = 'w${next++}';
      // A note is full of links and tags, and they must survive like any other word.
      return switch (next % 6) {
        0 => '[[$now]]',
        1 => '[[N1|$now]]',
        2 => '#$now',
        _ => now,
      };
    }

    final wires = <Wire>[];
    for (var i = 0; i < 120; i++) {
      final d = all[random.nextInt(count)];
      final files = d.files();
      final path = files.isEmpty ? null : files.keys.elementAt(random.nextInt(files.length));
      switch (random.nextInt(15)) {
        case 0:
          edits++;
          final name = 'N${random.nextInt(6)}';
          final note = d.vault.create('${word()} ${word()}\n${word()}');
          d.replica.scan();
          if (!d.vault.exists('$name.md')) {
            d.vault.rename(note.path, '$name.md');
            d.replica.scan();
          }
        case 1 when path != null:
          must.removeAll(of(files[path]!));
          d.vault.delete(path);
          d.replica.scan();
        case 2 when path != null:
          final to = random.nextBool()
              ? 'M${random.nextInt(6)}.md'
              : 'sub/N${random.nextInt(3)}.md';
          if (!d.vault.exists(to)) {
            d.vault.rename(path, to);
            d.replica.scan();
          }
        case 3 || 4 || 5 || 6 when path != null:
          edits++;
          final open = d.vault.open(path);
          final lines = open.content.text.split('\n');
          final at = random.nextInt(lines.length);
          switch (random.nextInt(4)) {
            case 0:
              lines.insert(at, word());
            case 1:
              must.removeAll(of(lines[at]));
              lines[at] = '${word()} ${word()}';
            case 2:
              lines[at] += ' ${word()}';
            case 3:
              must.removeAll(of(lines.removeAt(at)));
          }
          d.vault.save(open, lines.join('\n'));
          if (random.nextInt(3) > 0) d.replica.scan();
        case 14 when path != null:
          // Now and then the same picture on two devices.
          final picture = d.vault.addPicture(
              fakePicture(random.nextInt(40), length: random.nextInt(8) == 0 ? 300000 : 2000));
          final open = d.vault.open(path);
          d.vault.save(open, '${open.content.text}\n$picture');
          if (random.nextInt(3) > 0) d.replica.scan();
        case 7:
          // The app is closed and started again.
          cuts++;
          for (final wire in [...wires]) {
            if (wire.a == d || wire.b == d) {
              wire.cut();
              wires.remove(wire);
            }
          }
          d.stop();
          d.start();
        case 8 || 9 when wires.isNotEmpty:
          cuts++;
          wires.removeAt(random.nextInt(wires.length)).cut();
        case _:
          final other = all[random.nextInt(count)];
          if (other != d && !d.sessions.containsKey(other.book.me)) wires.add(Wire(d, other));
      }
      await pumpEventQueue(times: 1);
      for (var n = random.nextInt(12); n > 0 && wires.isNotEmpty; n--) {
        wires[random.nextInt(wires.length)].step(random);
        await null;
      }
    }
    for (final wire in wires) {
      wire.cut();
    }
    for (final d in all) {
      d.replica.scan();
    }
    for (var again = 0; again < 2; again++) {
      final wires = [
        for (var i = 0; i < count; i++)
          for (var k = i + 1; k < count; k++) Wire(all[i], all[k]),
      ];
      await settle(wires, random);
      for (final wire in wires) {
        wire.cut();
      }
    }
    expectSame(all);
    final text = all.first.files().values.join('\n');
    if (text.contains('Also changed')) both++;
    final have = of(text).toSet();
    // What one device removed while another worked on it may have gone.
    expect(must.difference(have), isEmpty, reason: 'round $round');
    for (final d in all) {
      expect(d.vault.missingPictures(), isEmpty, reason: '${d.name}, round $round');
      for (final note in d.files().values) {
        for (final path in PictureName.all(note)) {
          shown++;
          expect(Pictures.nameOf(d.vault.picture(path)!)!.path, path);
        }
      }
      for (final v in d.book.all()) {
        if (!v.deleted) expect(hashBytes(d.vault.read(v.path)), v.hash);
      }
      d.stop();
    }
  }
  // ignore: avoid_print
  print('$count devices: $edits edits, $cuts breaks, marks in $both of $rounds rounds, '
      '$shown pictures shown, 0 missing');
}
