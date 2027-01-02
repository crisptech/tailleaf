import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/vault/note_file.dart';
import 'package:tailleaf/vault/picture_name.dart';
import 'package:tailleaf/vault/pictures.dart';

import '../vault/fake_pictures.dart';
import 'devices.dart';

void main() {
  late Directory temp;
  var all = <Dev>[];

  setUp(() => temp = Directory.systemTemp.createTempSync('tailleaf_test'));
  tearDown(() {
    for (final d in all) {
      d.stop();
    }
    temp.deleteSync(recursive: true);
  });

  List<Dev> devices(int count) => all = [
        for (var i = 0; i < count; i++)
          Dev('D$i', Directory(p.join(temp.path, 'D$i'))..createSync()),
      ];

  /// Puts a new picture into a new note on [d].
  String show(Dev d, int seed, {int length = 5000}) {
    final line = d.vault.addPicture(fakePicture(seed, length: length, jpeg: seed.isOdd));
    write(d, '${d.name} $seed.md', '# $seed\n$line\nend');
    return PictureName.alone(line)!.path;
  }

  Map<String, String> pictures(Dev d) =>
      {for (final path in d.vault.files.pictures()) path: hashBytes(d.vault.picture(path)!)};

  test('50 each way, large and small', () async {
    final [a, b] = devices(2);
    for (var i = 0; i < 50; i++) {
      show(a, i, length: i % 10 == 0 ? 700000 : 3000 + i);
      show(b, 100 + i, length: i % 10 == 0 ? 262144 * 2 : 3000 + i);
    }
    await sync(a, b);
    expectSame([a, b]);
    expect(pictures(a).length, 100);
    expect(pictures(b), pictures(a));
    expect(a.vault.missingPictures(), isEmpty);
  });

  test('one that is added while both are connected', () async {
    final [a, b] = devices(2);
    final wire = Wire(a, b);
    await settle([wire], Random(1));
    final path = show(a, 1, length: 600000);
    await settle([wire], Random(1));
    expect(pictures(b).keys, [path]);
    for (final session in [...a.sessions.values, ...b.sessions.values]) {
      expect(session.left, 0);
      expect(session.problem, isNull);
    }
    // Nothing is sent twice.
    write(b, 'again.md', '![](Pictures/x)\n${PictureName.parse(path)!.markdown}');
    Wire.log.clear();
    await settle([wire], Random(1));
    expect(Wire.log.where((m) => m.contains('picture')), isEmpty);
    wire.cut();
  });

  test('a note goes before the rest of a large picture', () async {
    final [a, b] = devices(2);
    final wire = Wire(a, b);
    await settle([wire], Random(1));
    show(a, 1, length: 3000000);
    final random = Random(1);
    while (!b.vault.files.exists('D0 1.md')) {
      await pumpEventQueue(times: 1);
      wire.step(random);
    }
    write(a, 'urgent.md', 'text');
    await settle([wire], random);
    expect(pictures(b).length, 1);
    expect(b.files().keys, containsAll(['urgent.md', 'D0 1.md']));
    wire.cut();
  });

  test('cut at any moment, the next connection brings the rest', () async {
    final [a, b] = devices(2);
    final random = Random(7);
    var cuts = 0;
    for (var round = 0; round < 25; round++) {
      show(a, round, length: 400000);
      show(b, 100 + round, length: 400000);
      final wire = Wire(a, b);
      for (var i = random.nextInt(25); i > 0; i--) {
        await pumpEventQueue(times: 1);
        wire.step(random);
      }
      wire.cut();
      cuts++;
      expect(a.replica.fetching, isEmpty);
      expect(b.replica.fetching, isEmpty);
      for (final d in [a, b]) {
        // Whatever is there is complete.
        for (final path in d.vault.files.pictures()) {
          expect(d.vault.picture(path), isNotNull);
        }
      }
    }
    await sync(a, b);
    expect(cuts, 25);
    expect(pictures(a).length, 50);
    expect(pictures(b), pictures(a));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('with three devices it goes on through the one in the middle', () async {
    final [a, b, c] = devices(3);
    show(a, 1, length: 600000);
    show(c, 2);
    // C hears of the note from B before B has the picture.
    final wires = [Wire(b, c), Wire(a, b)];
    await settle(wires, Random(3));
    expectSame([a, b, c]);
    expect(pictures(c).length, 2);
    expect(pictures(b), pictures(c));
    expect(pictures(a), pictures(c));
    for (final wire in wires) {
      wire.cut();
    }
  });

  test('with three devices that all know each other, only one sends it', () async {
    final [a, b, c] = devices(3);
    show(a, 1, length: 600000);
    await sync(a, b);
    Wire.log.clear();
    final wires = [Wire(a, c), Wire(b, c)];
    await settle(wires, Random(3));
    expect(pictures(c), pictures(a));
    expect(Wire.log.where((m) => m.contains('{t: picture,')).length, 3);
    for (final wire in wires) {
      wire.cut();
    }
  });

  test('the device that was sending leaves, and the other one is asked', () async {
    final [a, b, c] = devices(3);
    show(a, 1, length: 1500000);
    await sync(a, b);
    final random = Random(3);
    final first = Wire(a, c);
    while (c.replica.fetching.isEmpty) {
      await pumpEventQueue(times: 1);
      first.step(random);
    }
    final second = Wire(b, c);
    await pumpEventQueue(times: 2);
    first.cut();
    await settle([second], random);
    expect(pictures(c), pictures(b));
    second.cut();
  });

  test('0.7.0 on the other side: notes sync, pictures come after its update', () async {
    final [a, b] = devices(2);
    b.knowsPictures = false;
    show(a, 1);
    write(b, 'old.md', 'text');
    await sync(a, b);
    expectSame([a, b]);
    expect(pictures(b), isEmpty);
    b.knowsPictures = true;
    await sync(a, b);
    expect(pictures(b), pictures(a));
    expect(pictures(b).length, 1);
  });

  test('one that is damaged here comes again', () async {
    final [a, b] = devices(2);
    final path = show(a, 1);
    await sync(a, b);
    b.vault.files.write(path, [1, 2, 3]);
    expect(b.vault.picture(path), isNull);
    await sync(a, b);
    expect(b.vault.picture(path), isNotNull);
  });

  test('nonsense from another device', () async {
    final [a, b] = devices(2);
    final bytes = fakePicture(1), name = Pictures.nameOf(bytes)!;
    write(b, 'x.md', name.markdown);
    final wire = Wire(a, b);
    await settle([wire], Random(1));
    final session = b.sessions.values.single;
    void hear(Map<String, Object?> values, [Uint8List? bytes]) =>
        session.receive((values: values, bytes: bytes));

    // A does not have it, and has said so.
    expect(session.left, 0);
    void offer() {
      hear({'t': 'picture-have', 'name': name.path});
      expect(session.left, 1);
    }

    offer();
    hear({'t': 'picture', 'name': name.path, 'at': 0, 'of': bytes.length}, fakePicture(2));
    expect(session.left, 0);
    offer();
    hear({'t': 'picture', 'name': name.path, 'at': 9, 'of': bytes.length}, bytes);
    expect(session.left, 0);
    offer();
    hear({'t': 'picture', 'name': name.path, 'at': 0, 'of': 1 << 40}, bytes);
    expect(session.left, 0);
    offer();
    hear({'t': 'picture', 'name': name.path, 'at': 0, 'of': bytes.length});
    expect(session.left, 0);
    // Never asked for.
    final other = fakePicture(3);
    hear({'t': 'picture', 'name': Pictures.nameOf(other)!.path, 'at': 0, 'of': other.length}, other);
    for (final bad in ['../x.png', 'Pictures/../../x.png', '', 'x.md']) {
      hear({'t': 'picture', 'name': bad, 'at': 0, 'of': 5}, Uint8List(5));
      hear({'t': 'picture-want', 'names': [bad]});
      hear({'t': 'picture-have', 'name': bad});
      hear({'t': 'picture-none', 'name': bad});
    }
    await settle([wire], Random(1));
    expect(b.vault.files.pictures(), isEmpty);
    expect(a.vault.files.pictures(), isEmpty);
    expect(b.replica.fetching, isEmpty);

    offer();
    hear({'t': 'picture', 'name': name.path, 'at': 0, 'of': bytes.length}, bytes);
    expect(b.vault.picture(name.path), bytes);
    wire.cut();
  });
}
