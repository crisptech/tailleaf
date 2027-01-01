import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:tailleaf/vault/convert.dart';
import 'package:tailleaf/vault/key_file.dart';
import 'package:tailleaf/vault/note_file.dart';
import 'package:tailleaf/vault/note_index.dart';
import 'package:tailleaf/vault/picture_name.dart';
import 'package:tailleaf/vault/pictures.dart';
import 'package:tailleaf/vault/vault.dart';

import 'fake_pictures.dart';

class Stopped extends Error {}

void main() {
  const passphrase = 'correct horse battery';
  final sodium = loadSodium();
  KeyFile.memory = 8 << 20;
  late Directory temp;
  late VaultPlace place;

  VaultPlace placeIn(Directory folder) => VaultPlace(
        root: p.join(folder.path, 'notes'),
        index: p.join(folder.path, 'data', 'index.db'),
        book: p.join(folder.path, 'data', 'sync.db'),
        keyCopy: p.join(folder.path, 'data', 'key.json'),
      );

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tailleaf_test');
    place = placeIn(temp);
  });
  tearDown(() {
    diskStep = () {};
    temp.deleteSync(recursive: true);
  });

  Vault plain(VaultPlace place) => Vault(Directory(place.root), File(place.index))..refresh();

  Vault sealed(VaultPlace place) {
    final file = place.readKey()!;
    final data = file.unlock(sodium, passphrase);
    final keys = VaultKeys(sodium, data);
    data.dispose();
    if (file.isClearing) Converter(place, sodium).finishTurningOn(keys);
    return Vault(Directory(place.root), File(VaultPlace.sealed(place.index)), keys: keys)
      ..refresh();
  }

  test('what a file is', () {
    expect(Pictures.kindOf(fakePicture(1)), (type: 'png', width: 40, height: 30));
    expect(Pictures.kindOf(fakePicture(1, jpeg: true)), (type: 'jpg', width: 40, height: 30));
    for (var length = 0; length < 60; length++) {
      for (final jpeg in [false, true]) {
        final all = fakePicture(length, jpeg: jpeg);
        Pictures.kindOf(Uint8List.sublistView(all, 0, length));
        Pictures.kindOf(Uint8List.sublistView(all, length));
      }
    }
    expect(Pictures.kindOf(utf8.encode('GIF89a and more text than that')), isNull);
  });

  test('stored once, read back, and only if it is what its name says', () {
    final vault = plain(place);
    final bytes = fakePicture(1);
    final line = vault.addPicture(bytes);
    expect(vault.addPicture(bytes), line);
    final name = PictureName.alone(line)!;
    expect(vault.picture(name.path), bytes);
    expect(vault.list(), isEmpty, reason: 'a picture is no note');
    expect(vault.refresh(), isFalse);
    expect(vault.picture('Pictures/../secret.png'), isNull);
    expect(() => vault.addPicture(utf8.encode('no picture')), throwsA(isA<VaultException>()));
    expect(() => vault.addPicture(fakePicture(1, length: Pictures.largest + 1)),
        throwsA(isA<VaultException>()));
    expect(() => vault.addPicture(fakePicture(1, width: 9000)), throwsA(isA<VaultException>()));

    expect(vault.pictures.put(name, fakePicture(2)), isFalse);
    expect(vault.picture(name.path), bytes);

    // Damaged on the disk: it counts as missing, so another device can send it again.
    vault.create('a\n$line');
    expect(vault.missingPictures(), isEmpty);
    File(p.join(place.root, name.path)).writeAsBytesSync(bytes.sublist(0, 4000));
    expect(vault.picture(name.path), isNull);
    expect(vault.missingPictures(), [name]);
    expect(vault.pictures.put(name, bytes), isTrue);
    expect(vault.missingPictures(), isEmpty);
    vault.close();
  });

  test('the index knows which notes show it, and the search does not find its digits', () {
    final vault = plain(place);
    final line = vault.addPicture(fakePicture(1));
    final name = PictureName.alone(line)!;
    File(p.join(place.root, name.path)).deleteSync();
    var note = vault.create('Garden\n$line\nroses');
    expect(vault.missingPictures(), [name]);
    expect(vault.missingPictures(note.path), [name]);
    expect(vault.search(name.hash.substring(0, 8)), isEmpty);
    expect(vault.search('roses').single.snippet, 'Picture · roses');
    expect(vault.list().single.snippet, 'Picture · roses');
    note = vault.save(note, 'Garden\nroses').note;
    expect(vault.missingPictures(), isEmpty);
    note = vault.save(note, 'Garden\n$line').note;
    expect(vault.missingPictures(), [name]);
    final trashed = vault.delete(note.path);
    expect(vault.missingPictures(), isEmpty);
    vault.restore(trashed, note.path);
    expect(vault.missingPictures(), [name]);
    vault.close();
  });

  test('an index from 0.7.0 learns the pictures without reading the notes again', () {
    final name = Pictures.nameOf(fakePicture(1))!;
    final file = File(p.join(temp.path, 'old.db'));
    final index = NoteIndex.open(file);
    for (final (path, body) in [('a.md', 'x\n${name.markdown}'), ('b.md', 'Pictures/ none')]) {
      index.put(
          path: path, title: path, snippet: '', modified: 1, size: 1, hash: 'h', body: 'later');
      expect(index.pictures(), isEmpty);
      final db = sqlite3.open(file.path)
        ..execute('UPDATE text SET body = ? WHERE title = ?', [body, path]);
      db.close();
    }
    index.close();
    sqlite3.open(file.path)
      ..execute('DROP TABLE pictures')
      ..execute('PRAGMA user_version = 3')
      ..close();
    final now = NoteIndex.open(file);
    expect(now.pictures(), {name.path});
    expect(now.pictures('a.md'), {name.path});
    expect(now.hashes().length, 2);
    now.close();
  });

  test('after a visit of 0.7.0, which knows no pictures, they are looked up again', () {
    final before = Pictures.nameOf(fakePicture(1))!, after = Pictures.nameOf(fakePicture(2))!;
    final file = File(p.join(temp.path, 'back.db'));
    final index = NoteIndex.open(file)
      ..put(
          path: 'a.md', title: 'a', snippet: '', modified: 1, size: 1, hash: 'h', body: before.markdown);
    expect(index.pictures(), {before.path});
    index.close();
    // What 0.7.0 leaves behind: its own version, new text, the pictures of before.
    sqlite3.open(file.path)
      ..execute('UPDATE text SET body = ?', [after.markdown])
      ..execute('PRAGMA user_version = 3')
      ..close();
    for (var round = 0; round < 2; round++) {
      final now = NoteIndex.open(file);
      expect(now.pictures(), {after.path});
      expect(now.hashes().length, 1);
      now.close();
    }
  });

  test('an index from 0.8.0 shows tables without bars, and nothing else is written again', () {
    final file = File(p.join(temp.path, 'bars.db'));
    NoteIndex.open(file)
      ..put(
          path: 'a.md',
          title: '| Plant | Water |',
          snippet: '|---|---| \u00B7 | Basil | daily |',
          modified: 1,
          size: 1,
          hash: 'h',
          body: '| Plant | Water |\n|---|---|\n| Basil | **daily** |')
      ..put(path: 'b.md', title: 'b', snippet: 'kept', modified: 1, size: 1, hash: 'h', body: 'z')
      ..close();
    sqlite3.open(file.path)
      ..execute('PRAGMA user_version = 4')
      ..close();
    final now = NoteIndex.open(file);
    final notes = {for (final note in now.all()) note.path: note};
    expect(notes['a.md']!.title, 'Plant \u00B7 Water');
    expect(notes['a.md']!.snippet, 'Basil \u00B7 daily');
    expect(notes['b.md']!.snippet, 'kept');
    expect(now.search('basil').single.snippet, isNot(contains('|')));
    now.close();
  });

  // ------------------------------------------------------------- encryption

  /// Notes with pictures, one of them only in a deleted note and one in none.
  Map<String, String> fill(VaultPlace place) {
    final vault = plain(place);
    final all = <String, String>{};
    String add(int i) {
      final bytes = fakePicture(i, length: 3000 + i, jpeg: i.isOdd);
      final line = vault.addPicture(bytes);
      all[PictureName.alone(line)!.path] = hashBytes(bytes);
      return line;
    }

    vault.put('One.md', utf8.encode('# One\n${add(1)}\n${add(2)}'), DateTime(2026));
    vault.put('Gone.md', utf8.encode('# Gone\n${add(3)}'), DateTime(2026));
    vault.delete('Gone.md');
    add(4);
    vault.close();
    return all;
  }

  Map<String, String> picturesOf(Vault vault) => {
        for (final path in vault.files.pictures()) path: hashBytes(vault.picture(path)!),
      };

  Map<String, String> now(VaultPlace place) {
    final vault = place.readKey() == null ? plain(place) : sealed(place);
    final all = picturesOf(vault);
    expect(vault.list().single.path, 'One.md');
    expect(vault.missingPictures(), isEmpty);
    vault.close();
    return all;
  }

  /// Files that begin like a picture, or have a name of one.
  List<String> readable(Directory folder) => [
        for (final entry in folder.listSync(recursive: true).whereType<File>())
          if (Pictures.kindOf(entry.readAsBytesSync()) != null ||
              RegExp(r'\d+x\d+').hasMatch(p.basename(entry.path)))
            entry.path,
      ];

  test('encrypted and readable again, nothing left over', () {
    final before = fill(place);
    expect(readable(temp).length, 4);
    Converter(place, sodium).turnOn(passphrase);
    expect(readable(temp), isEmpty);
    expect(now(place), before);
    expect(Directory(p.join(place.root, 'Pictures')).existsSync(), isFalse);

    final vault = sealed(place);
    final line = vault.addPicture(fakePicture(9));
    vault.close();
    expect(readable(temp), isEmpty);
    before[PictureName.alone(line)!.path] = hashBytes(fakePicture(9));
    expect(now(place), before);

    Converter(place, sodium).turnOff(passphrase);
    expect(now(place), before);
    expect(place.sealedFolder.existsSync(), isFalse);
  });

  test('a readable picture that another program puts there gets encrypted as well', () {
    fill(place);
    Converter(place, sodium).turnOn(passphrase);
    final bytes = fakePicture(7), name = Pictures.nameOf(bytes)!;
    File(p.join(place.root, name.path))
      ..parent.createSync()
      ..writeAsBytesSync(bytes);
    final vault = sealed(place);
    expect(Converter(place, sodium).strays, 1);
    Converter(place, sodium).absorb(vault.keys!);
    expect(readable(temp), isEmpty);
    expect(vault.picture(name.path), bytes);
    vault.close();
  });

  test('a changed encrypted picture is noticed, and can come again', () {
    final before = fill(place);
    Converter(place, sodium).turnOn(passphrase);
    final folder = Directory(p.join(place.sealedFolder.path, 'Pictures'));
    for (final file in folder.listSync().whereType<File>()) {
      final bytes = file.readAsBytesSync();
      file.writeAsBytesSync(bytes..[bytes.length ~/ 2] ^= 1);
    }
    final vault = sealed(place);
    final shown = vault.missingPictures(), all = before.keys.map((n) => PictureName.parse(n)!);
    expect(shown, isEmpty, reason: 'not looked at yet');
    for (final name in all) {
      expect(vault.picture(name.path), isNull);
    }
    expect(vault.missingPictures().length, 2);
    for (final i in [1, 2, 3, 4]) {
      final bytes = fakePicture(i, length: 3000 + i, jpeg: i.isOdd);
      expect(vault.pictures.put(Pictures.nameOf(bytes)!, bytes), isTrue);
    }
    expect(picturesOf(vault), before);
    vault.close();
  });

  for (final turningOn in [true, false]) {
    test('stopped at every step of turning it ${turningOn ? 'on' : 'off'}, none is lost', () {
      final origin = placeIn(Directory(p.join(temp.path, 'origin')));
      final before = fill(origin);
      if (!turningOn) Converter(origin, sodium).turnOn(passphrase);

      void copy(Directory from, Directory to) {
        to.createSync(recursive: true);
        for (final entry in from.listSync()) {
          final next = p.join(to.path, p.basename(entry.path));
          entry is Directory ? copy(entry, Directory(next)) : (entry as File).copySync(next);
        }
      }

      var stops = 0;
      for (var stop = 1;; stop++) {
        final folder = Directory(p.join(temp.path, 'run$stop'));
        copy(Directory(p.join(temp.path, 'origin')), folder);
        final here = placeIn(folder);
        var step = 0;
        diskStep = () {
          if (++step >= stop) throw Stopped();
        };
        var finished = false;
        try {
          final converter = Converter(here, sodium);
          turningOn ? converter.turnOn(passphrase) : converter.turnOff(passphrase);
          finished = true;
        } on Stopped {
          stops++;
        }
        diskStep = () {};
        Converter(here, sodium).tidy();
        expect(now(here), before, reason: 'stopped at step $stop');
        if (here.readKey() != null) {
          expect(readable(folder), isEmpty, reason: 'stopped at step $stop');
        } else {
          expect(here.sealedFolder.existsSync(), isFalse, reason: 'stopped at step $stop');
        }
        folder.deleteSync(recursive: true);
        if (finished) break;
      }
      // ignore: avoid_print
      print('stopped at $stops steps');
      expect(stops, greaterThan(20));
    });
  }
}
