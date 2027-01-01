import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/sync/letters.dart';
import 'package:tailleaf/sync/replica.dart';
import 'package:tailleaf/sync/sync_book.dart';
import 'package:tailleaf/vault/boxes.dart';
import 'package:tailleaf/vault/key_file.dart';
import 'package:tailleaf/vault/note_file.dart';
import 'package:tailleaf/vault/picture_name.dart';
import 'package:tailleaf/vault/vault.dart';

import '../vault/fake_pictures.dart';
import 'letter_devices.dart';
import 'random_letters.dart';

void main() {
  setUp(fastKeys);

  group('letters', () {
    test('a note reaches a locked device, which can only read it once it is open', () {
      final [a, b] = boxDevices(2);
      final (box, _) = a.store.boxes.make(a.store.sodium, word, pin);
      a.unlock(box);
      a.write('Plan.md', '# Plan\nhidden words');
      carry(a, b);
      expect(b.store.boxes.all(), [box]);
      expect(b.store.all(box), hasLength(1));
      expect(b.store.boxes.find(b.store.sodium, ' Red  LAMP '), [box]);
      b.unlock(box);
      expect(b.files(), isEmpty);
      expect(b.open!.read(), isTrue);
      expect(b.files(), {'Plan.md': '# Plan\nhidden words'});
      expect(b.open!.read(), isFalse);
      for (final d in [a, b]) {
        d.lock();
        for (final file in d.home.listSync(recursive: true).whereType<File>()) {
          expect(file.path, isNot(contains('Plan')));
          final text = latin1.decode(file.readAsBytesSync());
          for (final secret in ['hidden words', 'Plan', word, pin]) {
            expect(text.contains(secret), isFalse, reason: '$secret in ${file.path}');
          }
        }
      }
      expect(LetterWire.seen.join(), isNot(contains('Plan')));
    });

    test('devices without a private folder have nothing to say, and can', () {
      final [a, b] = boxDevices(2);
      for (final d in [a, b]) {
        d.store = LetterStore(Directory(p.join(d.home.path, 'not there')));
        expect(d.store.boxes.find(d.store.sodium, word), isEmpty);
      }
      carry(a, b);
      a.store.boxes.make(a.store.sodium, word, pin);
      carry(a, b);
      expect(b.store.boxes.find(b.store.sodium, word), hasLength(1));
    });

    test('changes on both sides are joined, whoever is locked meanwhile', () {
      final [a, b] = boxDevices(2);
      final (box, _) = a.store.boxes.make(a.store.sodium, word, pin);
      a.unlock(box);
      a.write('N.md', 'one\ntwo\nthree\nfour\nfive');
      carry(a, b);
      b.unlock(box);
      b.open!.read();
      a.write('N.md', 'one A\ntwo\nthree\nfour\nfive');
      b.write('N.md', 'one\ntwo\nthree\nfour\nfive B');
      a.lock();
      carry(a, b);
      a.unlock(box);
      a.open!.read();
      b.open!.read();
      carry(a, b);
      expect(a.files(), {'N.md': 'one A\ntwo\nthree\nfour\nfive B'});
      expect(b.files(), a.files());
    });

    test('a letter that waited counts as soon as a later one brings the same text', () {
      final [a, phone, b] = boxDevices(3, mobile: (i) => i == 1);
      final (box, _) = a.store.boxes.make(a.store.sodium, word, pin);
      a.unlock(box);
      a.write('N.md', 'one');
      carry(a, phone);
      carry(a, b);
      phone.unlock(box);
      phone.open!.read();
      b.unlock(box);
      b.open!.read();
      // Computer b and the phone change it apart from each other, and a gets to the
      // same text as b, after it has seen what the phone did.
      b.write('N.md', 'one\ntwo');
      b.lock();
      phone.write('N.md', 'one\nfrom the phone');
      carry(a, phone);
      a.write('N.md', 'one\ntwo');
      phone.lock();
      carry(b, phone);
      carry(a, phone);
      phone.unlock(box);
      phone.open!.read();
      expect([a.files(), phone.files()], everyElement({'N.md': 'one\ntwo'}));
      expect(phone.open!.replica.digest(), a.open!.replica.digest());
    });

    test('if the device that joins stays away, the other does it after a while', () {
      final [a, b] = boxDevices(2, mobile: (i) => i == 1);
      final (box, _) = a.store.boxes.make(a.store.sodium, word, pin);
      a.unlock(box);
      a.write('N.md', 'one\ntwo\nthree');
      carry(a, b);
      b.unlock(box);
      b.open!.read();
      a.write('N.md', 'one A\ntwo\nthree');
      b.write('N.md', 'one\ntwo\nthree B');
      a.lock();
      carry(a, b);
      expect(b.files(), {'N.md': 'one\ntwo\nthree B'});
      b.later = const Duration(minutes: 11);
      expect(b.open!.read(), isTrue);
      expect(b.files(), {'N.md': 'one A\ntwo\nthree B'});
      a.unlock(box);
      carry(a, b);
      a.open!.read();
      carry(a, b);
      expect(a.files(), b.files());
    });

    test('pictures go along, deletions too', () {
      final [a, b] = boxDevices(2);
      final (box, _) = a.store.boxes.make(a.store.sodium, word, pin);
      a.unlock(box);
      final bytes = fakePicture(3, length: 700000);
      final picture = a.open!.vault.addPicture(bytes);
      a.write('N.md', 'look\n$picture');
      carry(a, b);
      b.unlock(box);
      b.open!.read();
      final name = PictureName.all(b.files()['N.md']!).single;
      expect(b.open!.vault.picture(name), bytes);
      a.open!.vault.delete('N.md');
      a.open!.scan();
      carry(a, b);
      expect(b.files(), isEmpty);
      expect(b.open!.vault.trash(), hasLength(1));
    });

    test('lost databases are made again from the letters', () {
      final [a, b] = boxDevices(2);
      final (box, _) = a.store.boxes.make(a.store.sodium, word, pin);
      a.unlock(box);
      a.write('N.md', 'one');
      a.write('M.md', 'two');
      carry(a, b);
      a.lock();
      for (final file in a.store.boxes.folder(box).listSync(recursive: true).whereType<File>()) {
        if (file.path.endsWith('.db') || file.path.endsWith('.tlf')) file.deleteSync();
      }
      a.unlock(box);
      a.open!.read();
      expect(a.files(), {'N.md': 'one', 'M.md': 'two'});
    });

    test('a changed passphrase reaches the other device, an older one does not come back', () {
      final [a, b] = boxDevices(2);
      final sodium = a.store.sodium;
      final (box, recovery) = a.store.boxes.make(sodium, word, pin);
      carry(a, b);
      final next = a.store.boxes.change(sodium, box, pin, 'quite another one', word: 'blue door');
      carry(a, b);
      for (final d in [a, b]) {
        final key = d.store.boxes.key(box)!;
        expect(key['changes'], 2);
        expect(() => key.unlock(sodium, pin), throwsA(isA<WrongSecret>()));
        expect(() => key.unlock(sodium, recovery), throwsA(isA<WrongSecret>()));
        key.unlock(sodium, 'quite another one').dispose();
        key.unlock(sodium, next).dispose();
        expect(d.store.boxes.find(sodium, word), isEmpty);
        expect(d.store.boxes.find(sodium, 'blue door'), [box]);
      }
    });

    test('nobody else can write a letter, change one, or replace the key', () {
      final [a, b, c] = boxDevices(3);
      final sodium = a.store.sodium;
      final (box, _) = a.store.boxes.make(sodium, word, pin);
      a.unlock(box);
      a.write('N.md', 'one');
      carry(a, b);
      final name = a.store.all(box).values.single;
      final real = a.store.read(box, name)!;
      final later = LetterName(name.tag, name.device, name.number + 1);
      var refused = 0;
      void refuse(bool taken) {
        expect(taken, isFalse);
        refused++;
      }

      // The same letter under a newer number.
      refuse(b.store.put(box, later, real));
      for (var i = 0; i < real.length; i += max(1, real.length ~/ 60)) {
        refuse(b.store.put(box, later, Uint8List.fromList(real)..[i] ^= 1));
        refuse(b.store.put(box, later, Uint8List.sublistView(real, 0, i)));
      }
      // One that is made well, but for another box.
      final (other, _) = c.store.boxes.make(sodium, word, pin);
      c.unlock(other);
      c.write('N.md', 'evil');
      final foreign = c.store.read(other, c.store.all(other).values.single)!;
      refuse(b.store.put(box, later, foreign));
      refuse(b.store.putKey(box, c.store.boxes.key(other)!.toJson()));
      refuse(b.store.putKey(box, {...a.store.boxes.key(box)!.toJson(), 'changes': 9}));
      refuse(b.store.putKey('../$box', a.store.boxes.key(box)!.toJson()));
      refuse(b.store.putKey(box, a.store.boxes.key(box)!.toJson()));
      for (final bad in ['../../evil', '${name.place}-0', '${name.place}-1/../x', '']) {
        expect(LetterName.parse(bad), isNull);
        refused++;
      }
      b.unlock(box);
      b.open!.read();
      expect(b.files(), {'N.md': 'one'});
      // ignore: avoid_print
      print('$refused hostile letters and keys refused');
    });

    test('a damaged letter is not used, and nothing else suffers', () {
      final [a, b] = boxDevices(2);
      final (box, _) = a.store.boxes.make(a.store.sodium, word, pin);
      a.unlock(box);
      a.write('N.md', 'one');
      a.write('M.md', 'two');
      carry(a, b);
      final letters = b.store.all(box).values.toList();
      File(p.join(b.home.path, box, 'letters', '${letters.first}')).writeAsBytesSync([1, 2, 3]);
      b.unlock(box);
      b.open!.read();
      expect(b.files(), hasLength(1));
    });

    test('moving a note in keeps what is there under the same name', () {
      final [a] = boxDevices(1);
      final (box, _) = a.store.boxes.make(a.store.sodium, word, pin);
      a.unlock(box);
      a.write('N.md', 'mine');
      final bytes = utf8.encode('from outside');
      final letter = a.open!.moveIn('N.md', bytes, 1700000000000, const {});
      expect(a.store.hasMoved(letter), isTrue);
      expect(a.store.hasMoved('$letter/..'), isTrue);
      expect(a.store.hasMoved(letter.replaceFirst(RegExp(r'\d+$'), '${1 << 51}')), isFalse);
      expect(a.files().values.toSet(), {'mine', 'from outside'});
      expect(a.open!.vault.list().last.modified.millisecondsSinceEpoch, 1700000000000);
    });

    for (final count in [2, 3]) {
      test('$count devices, locked and cut at random: nothing is lost',
          () => randomLetters(count), timeout: const Timeout(Duration(minutes: 20)));
    }
  });

  group('the secret word and the key', () {
    test('rules for the word, the PIN and the passphrase', () {
      expect(Boxes.problemWith(' ab '), isNotNull);
      expect(Boxes.problemWith('lamp'), isNull);
      expect(KeyFile.problemWith('12345', pin: true), contains('6 digits'));
      expect(KeyFile.problemWith('123456', pin: true), isNull);
      expect(KeyFile.problemWith('123456'), isNotNull);
      expect(KeyFile.problemWith('abc123', pin: true), isNotNull);
    });

    test('two folders can have the same word, and each opens with its own PIN', () {
      final [a] = boxDevices(1);
      final sodium = a.store.sodium;
      final (one, _) = a.store.boxes.make(sodium, word, pin);
      final (two, _) = a.store.boxes.make(sodium, word, '999999');
      expect(a.store.boxes.find(sodium, word), unorderedEquals([one, two]));
      expect(a.store.boxes.find(sodium, 'another'), isEmpty);
      a.store.boxes.key(two)!.unlock(sodium, '999999').dispose();
      expect(() => a.store.boxes.key(one)!.unlock(sodium, '999999'), throwsA(isA<WrongSecret>()));
    });

    test('stopped at any step, making one leaves all or nothing, and changing one a key that opens',
        () {
      addTearDown(() => diskStep = () {});
      var stops = 0;
      for (var at = 0;; at++) {
        final [a] = boxDevices(1);
        var step = 0;
        diskStep = () {
          if (step++ == at) throw const FileSystemException('stopped');
        };
        try {
          a.store.boxes.make(a.store.sodium, word, pin);
        } on FileSystemException {
          stops++;
          diskStep = () {};
          expect(a.store.boxes.all(), isEmpty);
          continue;
        }
        break;
      }
      for (var at = 0;; at++) {
        final [a] = boxDevices(1);
        diskStep = () {};
        final (box, _) = a.store.boxes.make(a.store.sodium, word, pin);
        var step = 0;
        diskStep = () {
          if (step++ == at) throw const FileSystemException('stopped');
        };
        try {
          a.store.boxes.change(a.store.sodium, box, pin, 'the next one');
        } on FileSystemException {
          stops++;
          final key = LetterStore(a.home).boxes.key(box)!;
          var opens = 0;
          for (final secret in [pin, 'the next one']) {
            try {
              key.unlock(a.store.sodium, secret).dispose();
              opens++;
            } on WrongSecret {
              // The other one has to.
            }
          }
          expect(opens, 1);
          continue;
        }
        break;
      }
      // ignore: avoid_print
      print('stopped $stops times');
    });

    test('stopped at any step of moving a note in, there is always a whole one', () {
      addTearDown(() => diskStep = () {});
      final text = '# Orchid\n\nzebra wallpaper\n\n';
      final samplePng = fakePicture(7);
      final picture = PictureName.make(hashBytes(samplePng), 40, 30, 'png')!;
      var stops = 0;
      for (var at = 0;; at++) {
        final [a] = boxDevices(1);
        final (box, _) = a.store.boxes.make(a.store.sodium, word, pin);
        final notes = Directory(p.join(a.home.path, 'notes'));
        final index = File(p.join(a.home.path, 'index.db')), book = File(p.join(a.home.path, 'sync.db'));
        (Vault, Replica) open() {
          final vault = Vault(notes, index)..refresh();
          return (vault, Replica(vault, SyncBook.open(book), announce: (_, _) {})..scan());
        }

        void shut((Vault, Replica) main) {
          main.$2.book.close();
          main.$1.close();
        }

        void move((Vault, Replica) main) {
          final note = main.$1.take('Orchid.md');
          final letter = a.open!.moveIn(note.path, note.bytes, note.modified, note.pictures);
          expect(main.$2.moveAway(note.path, note.hash, letter), isTrue);
          main.$2.scrub();
        }

        var main = open();
        expect(main.$1.pictures.put(picture, samplePng), isTrue);
        main.$1.put('Orchid.md', utf8.encode('$text![](${picture.path})'), DateTime(2026));
        main.$2.scan();
        a.unlock(box);
        var step = 0, stopped = false;
        diskStep = () {
          if (step++ == at) throw const FileSystemException('stopped');
        };
        try {
          move(main);
        } on Object {
          stopped = true;
        }
        diskStep = () {};
        // As after a start of the app.
        a.lock();
        shut(main);
        a.store = LetterStore(a.home);
        main = open();
        a.unlock(box);
        final outside = main.$1.exists('Orchid.md');
        final inside = a.files().values.where((t) => t.contains('zebra wallpaper')).length;
        expect(outside || inside == 1, isTrue, reason: 'step $at');
        if (outside) expect(main.$1.pictures.read(picture), samplePng, reason: 'step $at');
        if (!outside) expect(a.open!.vault.pictures.read(picture), samplePng, reason: 'step $at');
        // Done again, it is only inside, and nothing readable is left.
        if (outside) move(main);
        main.$2.scrub();
        expect(a.files().values, contains(contains('zebra wallpaper')));
        shut(main);
        a.lock();
        final left = [
          for (final f in a.home.listSync(recursive: true).whereType<File>())
            if (RegExp('zebra|wallpaper|orchid')
                .hasMatch('${f.path} ${latin1.decode(f.readAsBytesSync())}'.toLowerCase()))
              f.path,
        ];
        expect(left, isEmpty, reason: 'step $at');
        if (!stopped) break;
        stops++;
      }
      // ignore: avoid_print
      print('moving: stopped $stops times');
      expect(stops, greaterThan(3));
    });
  });
}
