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
