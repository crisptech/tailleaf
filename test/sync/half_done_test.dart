import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:tailleaf/sync/sync_book.dart';

import 'devices.dart';

/// Android may end the app at any moment, also after a note was written to its
/// file and before the sync book knows about it.
void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('tailleaf_test'));
  tearDown(() => temp.deleteSync(recursive: true));

  Dev dev(String name) =>
      Dev(name, Directory(p.join(temp.path, name))..createSync(recursive: true));

  List<String> trash(Dev d) {
    final folder = Directory(p.join(d.home.path, 'notes', '.trash'));
    return folder.existsSync() ? [for (final f in folder.listSync()) p.basename(f.path)] : [];
  }

  /// Like [settle], but looks after every message whether a note is missing.
  Future<void> watch(Wire wire, Random random, Set<String> all) async {
    for (var quiet = 0; quiet < 3; quiet++) {
      await pumpEventQueue(times: 3);
      while (wire.step(random)) {
        quiet = 0;
        expect(wire.a.files().keys.toSet(), containsAll(all), reason: Wire.log.last);
        await pumpEventQueue(times: random.nextInt(3));
      }
    }
  }

  const seeds = int.fromEnvironment('SEEDS', defaultValue: 20);
  // 128 put two notes in the trash in 0.1.0.
  for (final seed in [for (var i = 1; i <= seeds; i++) i, if (seeds < 128) 128]) {
    test('a phone stopped while notes arrive makes no note vanish on the computer, $seed',
        () async {
      final random = Random(seed);
      idSource = Random(seed);
      final pc = dev('pc'), phone = dev('phone');
      for (var i = 0; i < 12; i++) {
        write(pc, 'Note $i.md', 'Text of note $i\n');
      }
      final all = pc.files().keys.toSet();
      final first = Wire(pc, phone);
      for (var i = 0; i < 4 + random.nextInt(14); i++) {
        await pumpEventQueue(times: 2);
        first.step(random);
      }
      first.cut();
      phone.stop();
      // The files are there, the book does not know the last ones.
      final book = sqlite3.open(p.join(phone.home.path, 'sync.db'));
      book.execute('DELETE FROM notes WHERE rowid IN '
          '(SELECT rowid FROM notes ORDER BY rowid DESC LIMIT ${1 + random.nextInt(3)})');
      book.close();
      phone.start();

      // The connection breaks again, maybe after the phone has put doubles together
      // and before the computer has heard of it.
      final second = Wire(pc, phone);
      for (var i = random.nextInt(40); i > 0; i--) {
        await pumpEventQueue(times: 2);
        second.step(random);
        expect(pc.files().keys.toSet(), containsAll(all), reason: Wire.log.last);
      }
      second.cut();
      final third = Wire(pc, phone);
      await watch(third, random, all);
      third.cut();
      await sync(pc, phone);
      expectSame([pc, phone]);
      expect(pc.files().keys.toSet(), all);
      expect([...trash(pc), ...trash(phone)], isEmpty);
      pc.stop();
      phone.stop();
    });
  }
}
