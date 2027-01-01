import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/sync/letters.dart';
import 'package:tailleaf/sync/sync_book.dart';
import 'package:tailleaf/vault/note_file.dart';
import 'package:tailleaf/vault/picture_name.dart';
import 'package:tailleaf/vault/pictures.dart';

import '../vault/fake_pictures.dart';
import 'letter_devices.dart';

/// Devices that are locked, opened, started again and cut off at any moment, and only
/// ever see each other's letters.
///
/// More: `flutter test --dart-define=ROUNDS=100 --dart-define=SEED=1`.
Future<void> randomLetters(
  int count, {
  int seed = const int.fromEnvironment('SEED'),
  int rounds = const int.fromEnvironment('ROUNDS', defaultValue: 10),
}) async {
  final random = Random(seed + 7);
  idSource = Random(seed + 8);
  Iterable<String> of(String text) => RegExp(r'w\d+').allMatches(text).map((m) => m[0]!);
  var next = 0, edits = 0, cuts = 0, locks = 0, marks = 0, letters = 0;
  for (var round = 0; round < rounds; round++) {
    final home = Directory.systemTemp.createTempSync('tailleaf-test-');
    final all = [
      for (var i = 0; i < count; i++)
        BoxDev('D$i', Directory(p.join(home.path, 'D$i'))..createSync(), mobile: random.nextBool()),
    ];
    final (box, _) = all.first.store.boxes.make(all.first.store.sodium, word, pin);
    final key = all.first.store.boxes.key(box)!.unlock(all.first.store.sodium, pin);
    all.first.unlockWith(box, key);
    final must = <String>{};
    String fresh() {
      must.add('w$next');
      return 'w${next++}';
    }

    final wires = <LetterWire>[];
    void cut(LetterWire wire) {
      cuts++;
      wire.cut();
      wires.remove(wire);
    }

    for (var i = 0; i < 100; i++) {
      final d = all[random.nextInt(count)];
      final what = random.nextInt(16);
      if (what < 2) {
        // Locked and opened at any moment, and sometimes the app starts again.
        locks++;
        if (d.open != null) {
          d.lock();
        } else if (d.store.boxes.key(box) != null) {
          d.unlockWith(box, key);
          if (random.nextBool()) d.open!.read();
        }
        if (random.nextInt(4) == 0) {
          [for (final w in wires) if (w.a == d || w.b == d) w].forEach(cut);
          d.store = LetterStore(d.home);
          final was = d.open != null;
          d.lock();
          if (was) d.unlockWith(box, key);
        }
      } else if (what < 5) {
        if (wires.isNotEmpty && random.nextBool()) {
          cut(wires[random.nextInt(wires.length)]);
        } else {
          final other = all[random.nextInt(count)];
          if (other != d && !d.exchanges.containsKey(other)) wires.add(LetterWire(d, other));
        }
      } else if (d.open case final open?) {
        final files = d.files();
        final path = files.isEmpty ? null : files.keys.elementAt(random.nextInt(files.length));
        if (path == null || what == 5) {
          edits++;
          // Often the same name on two devices.
          final name = 'N${random.nextInt(6)}.md';
          final note = open.vault.create('${fresh()} ${fresh()}\n${fresh()}');
          open.scan();
          if (!open.vault.exists(name)) {
            open.vault.rename(note.path, name);
            open.scan();
          }
        } else if (what == 6) {
          must.removeAll(of(files[path]!));
          open.vault.delete(path);
          open.scan();
        } else if (what == 7) {
          final to = 'M${random.nextInt(6)}.md';
          if (!open.vault.exists(to)) {
            open.vault.rename(path, to);
            open.scan();
          }
        } else {
          edits++;
          final note = open.vault.open(path);
          final lines = note.content.text.split('\n');
          final at = random.nextInt(lines.length);
          switch (random.nextInt(4)) {
            case 0:
              lines.insert(at, fresh());
            case 1:
              must.removeAll(of(lines[at]));
              lines[at] = '${fresh()} ${fresh()}';
            case 2:
              lines[at] += ' ${fresh()}';
            case 3:
              if (random.nextInt(5) == 0) {
                final picture = open.vault.addPicture(
                    fakePicture(random.nextInt(40), length: random.nextInt(4) == 0 ? 300000 : 2000));
                lines.add(picture);
              } else {
                must.removeAll(of(lines.removeAt(at)));
              }
          }
          open.vault.save(note, lines.join('\n'));
          if (random.nextInt(3) > 0) open.scan();
        }
      }
      for (var n = random.nextInt(12); n > 0 && wires.isNotEmpty; n--) {
        wires[random.nextInt(wires.length)].step(random);
      }
    }
    while (wires.isNotEmpty) {
      cut(wires.last);
    }
    List<LetterWire> connect() => [
          for (var i = 0; i < count; i++)
            for (var k = i + 1; k < count; k++) LetterWire(all[i], all[k]),
        ];
    final now = connect();
    carryAll(now, random);
    for (final d in all) {
      if (d.open == null) d.unlockWith(box, key);
      d.open!.read();
    }
    carryAll(now, random);
    for (final w in now) {
      w.cut();
    }
    final want = all.first.files();
    for (final d in all) {
      expect(d.files(), want, reason: '${d.name}, round $round');
      expect(d.open!.replica.digest(), all.first.open!.replica.digest(), reason: 'round $round');
      for (final note in want.values) {
        for (final path in PictureName.all(note)) {
          expect(Pictures.nameOf(d.open!.vault.picture(path)!)!.path, path);
        }
      }
      for (final v in d.open!.sync.all()) {
        if (!v.deleted) expect(hashBytes(d.open!.vault.read(v.path)), v.hash);
      }
    }
    final text = want.values.join('\n');
    if (text.contains('Also changed')) marks++;
    letters += all.first.store.all(box).length;
    expect(must.difference(of(text).toSet()), isEmpty, reason: 'round $round');
    for (final d in all) {
      d.lock();
    }
    key.dispose();
    home.deleteSync(recursive: true);
  }
  // ignore: avoid_print
  print('$count devices: $edits edits, $locks locks, $cuts cuts, marks in $marks of $rounds '
      'rounds, $letters letters, 0 words lost');
}
