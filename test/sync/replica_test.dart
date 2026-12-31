import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/vault/vault.dart';

import 'devices.dart';

void main() {
  late Directory home;
  final devices = <Dev>[];

  setUp(() => home = Directory.systemTemp.createTempSync('tailleaf-test-'));
  tearDown(() {
    for (final d in devices) {
      d.stop();
    }
    devices.clear();
    home.deleteSync(recursive: true);
  });

  Dev device(String name) {
    final d = Dev(name, Directory(p.join(home.path, name))..createSync());
    devices.add(d);
    return d;
  }

  test('notes, edits, new names and deletes arrive', () async {
    final a = device('PC'), b = device('Phone');
    write(a, 'One.md', 'one');
    write(b, 'Two.md', 'two');
    write(b, 'folder/Three.md', 'three');
    await sync(a, b);
    expect(a.files(), {'One.md': 'one', 'Two.md': 'two', 'folder/Three.md': 'three'});
    expectSame([a, b]);

    write(b, 'One.md', 'one more');
    a.vault.files.move('Two.md', 'Zwei.md');
    a.vault.refresh();
    a.replica.scan();
    b.vault.delete('folder/Three.md');
    b.replica.scan();
    await sync(a, b);
    expect(a.files(), {'One.md': 'one more', 'Zwei.md': 'two'});
    expectSame([a, b]);
    expect(utf8.decode(a.vault.read('.trash/Three.md')), 'three', reason: 'can be got back');
  });

  /// Writes a note that was last changed on [day].
  void old(Dev d, String path, DateTime day) {
    d.vault.files.write(path, utf8.encode('$path of $day'));
    d.vault.files.setModified(path, day);
    d.vault.refresh();
    d.replica.scan();
  }

  Map<String, DateTime> dates(Dev d) => {for (final n in d.vault.list()) n.path: n.modified};

  final days = {
    'New.md': DateTime(2026, 11, 14, 9, 30),
    'Middle.md': DateTime(2026, 3, 2),
    'A old.md': DateTime(2025, 8, 2),
  };

  test('notes keep their dates on the other device', () async {
    final a = device('PC'), b = device('Phone');
    days.forEach((path, day) => old(a, path, day));
    old(b, 'From the phone.md', DateTime(2024));
    await sync(a, b);
    final all = {...days, 'From the phone.md': DateTime(2024)};
    expect(dates(a), all);
    expect(dates(b), all);
    expect(dates(b).keys, all.keys, reason: 'the same order');

    // A note that was changed or got another name while the app was closed.
    a.vault.files.move('Middle.md', 'Centre.md');
    old(a, 'New.md', DateTime(2026, 12));
    a.vault.refresh();
    a.replica.scan();
    await sync(a, b);
    expect(dates(b), {
      'New.md': DateTime(2026, 12),
      'Centre.md': DateTime(2026, 3, 2),
      'A old.md': DateTime(2025, 8, 2),
      'From the phone.md': DateTime(2024),
    });
    expect(dates(b), dates(a));
  });

  for (final first in ['PC', 'Phone', 'both']) {
    test('wrong dates from earlier versions are put right ($first updated first)', () async {
      final a = device('PC'), b = device('Phone');
      days.forEach((path, day) => old(a, path, day));
      await sync(a, b);
      // What 0.5.1 did: the time of pairing for every note.
      final pairing = DateTime(2026, 12, 28, 12);
      for (final d in [a, b]) {
        for (final v in d.book.all()) {
          d.book.put(v.change(modified: pairing.millisecondsSinceEpoch));
        }
        d.book.forgetDates();
      }
      for (final path in days.keys) {
        b.vault.files.setModified(path, pairing);
      }
      write(b, 'Later.md', 'written after pairing');
      final later = dates(b)['Later.md'];
      for (final d in [a, b]) {
        d
          ..stop()
          ..start()
          ..isOld = first != 'both' && d.name != first;
      }
      expect(dates(b)['New.md'], pairing);
      await sync(a, b);
      if (first != 'both') {
        expect(dates(b)['New.md'], pairing, reason: 'an old version cannot do it');
        for (final d in [a, b]) {
          d
            ..stop()
            ..start()
            ..isOld = false;
        }
        await sync(a, b);
      }
      for (final d in [a, b]) {
        expect(dates(d)..remove('Later.md'), days);
        expect(d.files(), hasLength(4));
      }
      expect(dates(b)['Later.md'], later);
      expectSame([a, b]);

      // Only once.
      Wire.log.clear();
      await sync(a, b);
      expect(Wire.log.where((line) => line.contains('t: dates')), isEmpty);
    });
  }

  test('edits on both sides are joined, also a second time', () async {
    final a = device('PC'), b = device('Phone');
    write(a, 'List.md', '- milk\n- eggs');
    await sync(a, b);
    write(a, 'List.md', '- milk\n- eggs\n- tea');
    write(b, 'List.md', '- oat milk\n- eggs');
    await sync(a, b);
    expect(a.files(), {'List.md': '- oat milk\n- eggs\n- tea'});
    expectSame([a, b]);
    write(a, 'List.md', '- oat milk\n- tea');
    write(b, 'List.md', '- oat milk\n- eggs\n- tea\n- rice');
    await sync(b, a);
    expect(a.files(), {'List.md': '- oat milk\n- tea\n- rice'});
    expectSame([a, b]);
  });

  test('writing wins over deleting', () async {
    final a = device('PC'), b = device('Phone');
    write(a, 'One.md', 'one');
    write(a, 'Two.md', 'two');
    await sync(a, b);
    a.vault.delete('One.md');
    a.replica.scan();
    write(b, 'One.md', 'one more');
    b.vault.delete('Two.md');
    b.replica.scan();
    write(a, 'Two.md', 'two more');
    await sync(a, b);
    expect(b.files(), {'One.md': 'one more', 'Two.md': 'two more'});
    expectSame([a, b]);
  });

  test('two notes with one name are both kept, equal ones become one', () async {
    final a = device('PC'), b = device('Phone');
    write(a, 'Untitled.md', 'from the PC');
    write(b, 'untitled.md', 'from the phone');
    write(a, 'Same.md', 'same');
    write(b, 'Same.md', 'same');
    await sync(a, b);
    expect(a.files().values.toSet(), {'from the PC', 'from the phone', 'same'});
    expect(a.files().length, 3);
    expectSame([a, b]);
  });

  test('an open note follows when sync moves it', () async {
    final a = device('PC'), b = device('Phone');
    write(a, 'One.md', 'one');
    await sync(a, b);
    final open = b.vault.open('One.md');
    a.vault.files.move('One.md', 'Uno.md');
    a.vault.refresh();
    a.replica.scan();
    await sync(a, b);
    final saved = b.vault.save(open, 'one, typed').note;
    expect(saved.path, 'Uno.md');
    expect(b.files(), {'Uno.md': 'one, typed'});
  });

  test('a folder that was emptied while closed empties no other device', () async {
    final a = device('PC'), b = device('Phone');
    for (var i = 0; i < 10; i++) {
      write(a, 'Note $i.md', 'text $i');
    }
    await sync(a, b);
    a.stop();
    final notes = Directory(p.join(a.home.path, 'notes'));
    for (final f in notes.listSync(recursive: true).whereType<File>()) {
      f.deleteSync();
    }
    a.start();
    await sync(a, b);
    expect(a.files().length, 10);
    expectSame([a, b]);
  });

  test('comparing ends, also if the other device has nothing to say', () async {
    final a = device('PC'), b = device('Phone'), c = device('Laptop');
    write(a, 'One.md', 'one');
    await sync(a, c);
    final wire = Wire(a, b);
    // The note comes from the laptop before the PC and the phone have compared.
    await sync(b, c);
    expect(a.sessions[b.book.me]!.compared, isFalse);
    await settle([wire], Random(1));
    expect(b.sessions[a.book.me]!.compared, isTrue);
    a.sessions[b.book.me]!.receive((values: {'t': 'pong'}, bytes: null));
    expect(a.sessions[b.book.me]!.compared, isTrue);
    wire.cut();
    expectSame([a, b, c]);
  });

  test('names from another device cannot leave the folder', () {
    expect(Vault.safePath('../../evil.md'), 'evil.md');
    expect(Vault.safePath('C:/Windows/x.md'), 'C/Windows/x.md');
    expect(Vault.safePath(r'..\..\evil.md'), isNot(contains(r'\')));
    expect(Vault.safePath('.trash/x.md'), 'trash/x.md');
    expect(Vault.safePath('/etc/CON.md'), 'etc/CON note.md');
    expect(Vault.safePath('x.exe'), 'x.exe.md');
    expect(Vault.safePath(''), 'Untitled.md');
  });

  test('damaged text is refused', () {
    final a = device('PC'), b = device('Phone');
    write(a, 'One.md', 'one');
    final version = a.book.all().single;
    b.replica.receive(version, Uint8List.fromList([1, 2]), a.asDevice, joins: false);
    expect(b.files(), isEmpty);
  });
}
