import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/sync/sync_book.dart';
import 'package:tailleaf/sync/version.dart';
import 'package:tailleaf/vault/convert.dart';
import 'package:tailleaf/vault/key_file.dart';
import 'package:tailleaf/vault/note_file.dart';
import 'package:tailleaf/vault/sealed_files.dart';
import 'package:tailleaf/vault/vault.dart';
import 'package:tailleaf/vault/vault_service.dart';

class Stopped extends Error {}

void main() {
  const passphrase = 'correct horse battery';
  late Directory temp;
  late VaultPlace place;
  final sodium = loadSodium();
  KeyFile.memory = 8 << 20;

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

  Vault open(VaultPlace place, [String secret = passphrase]) {
    final file = place.readKey()!;
    final data = file.unlock(sodium, secret);
    final keys = VaultKeys(sodium, data);
    data.dispose();
    if (file.isClearing) Converter(place, sodium).finishTurningOn(keys);
    return Vault(Directory(place.root), File(VaultPlace.sealed(place.index)), keys: keys)
      ..refresh();
  }

  /// Notes in folders, a deleted one, and a sync book with a paired device.
  void fill(VaultPlace place, {int notes = 6}) {
    final vault = Vault(Directory(place.root), File(place.index));
    for (var i = 0; i < notes; i++) {
      final folder = i % 3 == 0 ? 'Secretfolder/' : '';
      vault.put('${folder}Zanzibar $i.md', utf8.encode('# Zanzibar $i\n\nquokka é $i\r\n'),
          DateTime(2026, 1, 1 + i));
    }
    vault.put('Gone.md', utf8.encode('# Gone\n\nplatypus'), DateTime(2026));
    vault.delete('Gone.md');
    final book = SyncBook.open(File(place.book!));
    final version = NoteVersion(
        id: 'ab' * 8, path: 'Zanzibar 1.md', hash: 'x', clock: const Clock({'q': 1}), modified: 5);
    book
      ..putDevice(Device(
          id: 'wombat', name: 'Wombatphone', mobile: true, key: Uint8List(32), address: 'a', port: 1))
      ..put(version)
      ..putBase(version, 'wombat', utf8.encode('quokka base'), sure: true);
    book.close();
    vault.close();
  }

  Map<String, String> notesOf(Vault vault) => {
        for (final note in vault.list()) note.path: utf8.decode(vault.read(note.path)),
        for (final note in vault.trash()) 'deleted ${note.from}': utf8.decode(vault.read(note.path)),
      };

  Map<String, String> plainNotes(VaultPlace place) {
    final vault = Vault(Directory(place.root), File(place.index))..refresh();
    final notes = notesOf(vault);
    vault.close();
    return notes;
  }

  Map<String, String> sealedNotes(VaultPlace place, [String secret = passphrase]) {
    final vault = open(place, secret);
    final notes = notesOf(vault);
    vault.close();
    return notes;
  }

  /// Everything below [folder] that shows one of the words, in a name or inside.
  List<String> readable(Directory folder) {
    const words = ['zanzibar', 'quokka', 'platypus', 'secretfolder', 'wombat', 'gone'];
    final found = <String>[];
    for (final entry in folder.listSync(recursive: true)) {
      final name = p.relative(entry.path, from: folder.path).toLowerCase();
      final inside = entry is File ? latin1.decode(entry.readAsBytesSync()).toLowerCase() : '';
      for (final word in words) {
        if (name.contains(word)) found.add('$word in the name $name');
        // Also as Windows writes text.
        if (inside.contains(word) || inside.contains(word.split('').join('\u0000'))) {
          found.add('$word in $name');
        }
      }
      if (inside.startsWith('sqlite format')) found.add('a readable database: $name');
    }
    return found;
  }

  test('everything survives turning on and off, and nothing readable is left meanwhile', () {
    fill(place);
    final before = plainNotes(place);
    expect(before.length, 7);
    expect(readable(temp), isNotEmpty, reason: 'the search for words works');

    final steps = <(int, int)>[];
    final recovery = Converter(place, sodium)
        .turnOn(passphrase, onProgress: (done, all) => steps.add((done, all)));
    expect(readable(temp), isEmpty);
    expect(steps.last, (7, 7));
    expect(Directory(p.join(place.root, 'Secretfolder')).existsSync(), isFalse);

    expect(sealedNotes(place), before);
    expect(sealedNotes(place, recovery), before);
    expect(sealedNotes(place, recovery.toLowerCase().replaceAll('0', 'o').replaceAll('-', ' ')), before);
    expect(readable(temp), isEmpty);

    final keys = open(place);
    expect(keys.list().first.modified, DateTime(2026, 1, 6), reason: 'the order stays');
    expect(keys.search('quok').length, 6);
    final book = SyncBook.open(File(VaultPlace.sealed(place.book!)), key: keys.keys!.book);
    expect(book.devices().single.name, 'Wombatphone');
    expect(utf8.decode(book.base('ab' * 8, 'wombat', sure: true)!.bytes), 'quokka base');
    book.close();
    keys.close();

    Converter(place, sodium).turnOff(passphrase);
    expect(plainNotes(place), before);
    expect(place.sealedFolder.existsSync() || place.key.existsSync(), isFalse);
    expect(File(place.keyCopy!).existsSync(), isFalse);
    final again = SyncBook.open(File(place.book!));
    expect(again.devices().single.name, 'Wombatphone');
    again.close();
  });

  test('a wrong passphrase opens nothing, and a changed one works at once', () {
    fill(place);
    final first = Converter(place, sodium).turnOn(passphrase);
    final before = sealedNotes(place);
    for (final wrong in ['', 'correct horse batterz', 'Correct horse battery', '$passphrase ', 'A' * 32]) {
      expect(() => open(place, wrong), throwsA(isA<WrongSecret>()), reason: wrong);
    }
    expect(() => Converter(place, sodium).change('nonsense', 'another passphrase'),
        throwsA(isA<WrongSecret>()));
    expect(() => Converter(place, sodium).change(passphrase, 'short'), throwsA(isA<VaultException>()));

    final second = Converter(place, sodium).change(first, 'another passphrase');
    expect(second, isNot(first));
    expect(sealedNotes(place, 'another passphrase'), before);
    expect(sealedNotes(place, second), before);
    expect(() => open(place), throwsA(isA<WrongSecret>()));
    expect(() => open(place, first), throwsA(isA<WrongSecret>()));
  });

  test('losing one of the two key files loses nothing', () {
    fill(place);
    Converter(place, sodium).turnOn(passphrase);
    final before = sealedNotes(place);
    place.key.writeAsStringSync('{"tailleaf":');
    expect(sealedNotes(place), before);
    place.key.deleteSync();
    expect(sealedNotes(place), before);
    File(place.keyCopy!).deleteSync();
    expect(place.readKey, throwsA(isA<VaultException>()), reason: 'not an empty vault');
  });

  test('a key file cannot ask for more work than a device can do', () {
    Directory(place.root).createSync(recursive: true);
    Converter(place, sodium).turnOn(passphrase);
    final values = jsonDecode(place.key.readAsStringSync()) as Map<String, Object?>;
    for (final MapEntry(:key, :value) in {'memory': 1 << 40, 'rounds': 1000000}.entries) {
      place.key.writeAsStringSync(jsonEncode({...values, key: value}));
      expect(KeyFile.read(place.key), isNull, reason: key);
    }
  });

  test('changed, cut and swapped files are noticed, never overwritten, and delete nothing', () {
    fill(place);
    Converter(place, sodium).turnOn(passphrase);
    final vault = open(place);
    addTearDown(vault.close);
    final note = vault.open('Zanzibar 1.md');
    final files = place.sealedFolder.listSync().whereType<File>().toList();
    final file = files.singleWhere((f) {
      final bytes = f.readAsBytesSync();
      f.writeAsBytesSync([...bytes]..[bytes.length ~/ 2] ^= 1);
      try {
        vault.files.read('Zanzibar 1.md');
        f.writeAsBytesSync(bytes);
        return false;
      } on DamagedFile {
        f.writeAsBytesSync(bytes);
        return true;
      }
    });
    final good = file.readAsBytesSync();
    final random = Random(1);
    var tried = 0;
    void refuses(List<int> bytes) {
      file.writeAsBytesSync(bytes);
      expect(() => vault.files.read('Zanzibar 1.md'), throwsA(isA<DamagedFile>()));
      tried++;
    }

    for (var i = 0; i < good.length; i++) {
      refuses([...good]..[i] ^= 1 << random.nextInt(8));
    }
    for (var i = 1; i < good.length; i++) {
      refuses(good.sublist(0, i));
    }
    refuses(files.firstWhere((f) => f.path != file.path).readAsBytesSync());

    refuses([...good]..[60] ^= 4);
    vault.refresh();
    expect(vault.damaged, 1);
    expect(vault.list().length, 6, reason: 'damaged is not deleted');
    expect(() => vault.open('Zanzibar 1.md'), throwsA(isA<VaultException>()));
    final damaged = file.readAsBytesSync();
    final saved = vault.save(note, 'typed meanwhile');
    expect(saved.conflict, 'Zanzibar 1 (my copy).md');
    expect(file.readAsBytesSync(), damaged);
    expect(vault.open(saved.conflict!).content.text, 'typed meanwhile');
    expect(() => Converter(place, sodium).turnOff(passphrase), throwsA(isA<VaultException>()));
    expect(place.key.existsSync(), isTrue);
    // ignore: avoid_print
    print('$tried changed files, 0 opened');
  });

  test('two writes of the same text have nothing in common', () {
    Directory(place.root).createSync(recursive: true);
    Converter(place, sodium).turnOn(passphrase);
    final vault = open(place);
    addTearDown(vault.close);
    final seen = <String>{};
    for (var i = 0; i < 200; i++) {
      vault.files.write('A.md', utf8.encode('same'));
      final file = place.sealedFolder.listSync().whereType<File>().single;
      expect(seen.add(base64Encode(file.readAsBytesSync().sublist(4, 28))), isTrue);
    }
  });

  test('names that differ only in capitals both survive', () {
    // As a phone may have them. On Windows they cannot be made.
    final root = Directory(place.root)..createSync(recursive: true);
    File(p.join(root.path, 'Same.md')).writeAsStringSync('one');
    File(p.join(root.path, 'Same 2.md')).writeAsStringSync('two');
    Converter(place, sodium).turnOn(passphrase);
    final vault = open(place);
    expect(vault.exists('SAME.md'), isTrue);
    vault.rename('Same.md', 'same.md');
    vault.close();
    expect(sealedNotes(place), {'same.md': 'one', 'Same 2.md': 'two'});
  });

  test('a readable note from another program is encrypted on demand', () {
    fill(place);
    Converter(place, sodium).turnOn(passphrase);
    final vault = open(place);
    addTearDown(vault.close);
    File(p.join(place.root, 'Zanzibar 1.md')).writeAsStringSync('another quokka');
    File(p.join(place.root, 'picture.png')).writeAsStringSync('not a note');
    final converter = Converter(place, sodium);
    expect(converter.strays, 1);
    converter.absorb(vault.keys!);
    vault.refresh();
    expect(vault.open('Zanzibar 1.md').content.text, contains('quokka é 1'));
    expect(vault.open('Zanzibar 1 2.md').content.text, 'another quokka');
    expect(File(p.join(place.root, 'picture.png')).existsSync(), isTrue);
    expect(readable(temp), isEmpty);
  });

  test('a move that was cut off is finished, and never makes two notes', () {
    fill(place);
    Converter(place, sodium).turnOn(passphrase);
    for (var stop = 0;; stop++) {
      final vault = open(place);
      final before = notesOf(vault).values.toList()..sort();
      final from = vault.list().first.path, to = 'Moved $stop.md';
      var steps = 0;
      diskStep = () {
        if (steps++ == stop) throw Stopped();
      };
      var finished = false;
      try {
        vault.files.move(from, to);
        finished = true;
      } on Stopped {
        // The app is gone now.
      }
      diskStep = () {};
      vault.close();
      expect(sealedNotes(place).values.toList()..sort(), before, reason: 'stopped at $stop');
      if (finished) {
        expect(stop, greaterThan(2));
        break;
      }
    }
  });

  /// Stops [work] at each of its steps in turn, and often once more while the
  /// next start repairs it. Every note must be there after that.
  void stopEverywhere(String what, void Function(VaultPlace) prepare,
      void Function(Converter) work) {
    final original = Directory(p.join(temp.path, 'original'))..createSync();
    prepare(placeIn(original));
    final random = Random(3);
    var stops = 0, twice = 0, sealed = 0;
    late Map<String, String> before;
    for (var stop = 0;; stop++) {
      final folder = Directory(p.join(temp.path, 'try $stop'))..createSync();
      for (final entry in original.listSync(recursive: true)) {
        final target = p.join(folder.path, p.relative(entry.path, from: original.path));
        if (entry is Directory) Directory(target).createSync(recursive: true);
        if (entry is File) {
          File(target).parent.createSync(recursive: true);
          entry.copySync(target);
          File(target).setLastModifiedSync(entry.lastModifiedSync());
        }
      }
      final here = placeIn(folder);
      if (stop == 0) before = here.readKey() == null ? plainNotes(here) : sealedNotes(here);

      bool runs(int at, void Function() body) {
        var steps = 0;
        diskStep = () {
          if (steps++ == at) throw Stopped();
        };
        try {
          body();
          return true;
        } on Stopped {
          return false;
        } finally {
          diskStep = () {};
        }
      }

      final finished = runs(stop, () => work(Converter(here, sodium)));
      if (!finished) stops++;
      void nextStart() {
        Converter(here, sodium).tidy();
        if (here.readKey() != null) open(here).close();
      }

      if (random.nextBool() && !runs(random.nextInt(12), nextStart)) twice++;
      nextStart();
      final isSealed = here.readKey() != null;
      if (isSealed) sealed++;
      expect(isSealed ? sealedNotes(here) : plainNotes(here), before, reason: '$what, step $stop');
      if (isSealed) {
        expect(readable(folder), isEmpty, reason: '$what, step $stop');
      } else {
        expect(here.sealedFolder.existsSync() || here.newKey.existsSync(), isFalse,
            reason: '$what, step $stop');
      }
      final book = isSealed ? VaultPlace.sealed(here.book!) : here.book!;
      final vault = isSealed ? open(here) : null;
      final devices = SyncBook.open(File(book), key: vault?.keys!.book);
      expect(devices.devices().single.name, 'Wombatphone', reason: '$what, step $stop');
      devices.close();
      vault?.close();
      folder.deleteSync(recursive: true);
      if (finished) break;
    }
    expect(stops, greaterThan(20));
    // ignore: avoid_print
    print('$what: stopped at $stops steps, $twice of them twice, $sealed ended encrypted, 0 notes lost');
  }

  test('stopped at any step of turning on, no note is lost and none stays half', () {
    stopEverywhere('turning on', fill, (c) => c.turnOn(passphrase));
  });

  test('stopped at any step of turning off, no note is lost and none stays half', () {
    stopEverywhere('turning off', (place) {
      fill(place);
      Converter(place, sodium).turnOn(passphrase);
    }, (c) => c.turnOff(passphrase));
  });

  test('the vault opens only with the passphrase, and forgets nothing on the way', () async {
    fill(place);
    final before = plainNotes(place);
    Future<VaultService> start([String? secret]) => VaultService.start(
        root: place.root, indexFile: place.index, keyCopy: place.keyCopy, secret: secret);
    var service = await start();
    expect(service.isSealed, isFalse);
    await service.stop();

    final recovery = await VaultService.encrypt(place, passphrase);
    await expectLater(start(), throwsA(isA<VaultLocked>()));
    await expectLater(start('wrong passphrase'), throwsA(isA<WrongSecret>()));
    service = await start(passphrase);
    expect(service.isSealed, isTrue);
    await service.refresh();
    expect((await service.list()).length, 6);
    final note = await service.create('# Fresh\n\nquokka');
    await service.nameAfterTitle(note);
    await service.setLastNote('Fresh.md');
    await service.stop();
    expect(readable(temp), isEmpty);

    service = await start(recovery);
    expect(await service.lastNote(), 'Fresh.md');
    await service.stop();
    await VaultService.decrypt(place, passphrase);
    expect(plainNotes(place), {...before, 'Fresh.md': '# Fresh\n\nquokka'});
  });

  test('the key itself opens the notes, but only with the key file it came from', () async {
    fill(place);
    // One more is in the trash.
    final notes = plainNotes(place).length - 1;
    Future<VaultService> start(KeptKey key) => VaultService.start(
        root: place.root, indexFile: place.index, keyCopy: place.keyCopy, key: key);
    await VaultService.encrypt(place, passphrase);
    await expectLater(VaultService.keyOf(place, 'wrong passphrase'), throwsA(isA<WrongSecret>()));
    final key = await VaultService.keyOf(place, passphrase);
    var service = await start(key);
    await service.refresh();
    expect((await service.list()).length, notes);
    expect((await service.protection()).damaged, 0);
    await service.stop();

    // With a wrong key all notes would look damaged, so it must not get that far.
    await VaultService.changePassphrase(place, passphrase, 'another long phrase');
    await expectLater(start(key), throwsA(isA<WrongSecret>()));
    final now = place.readKey()!.id;
    await expectLater(start(KeptKey(Uint8List(31), now)), throwsA(isA<WrongSecret>()));
    service = await start(KeptKey(key.bytes, now));
    await service.refresh();
    expect((await service.list()).length, notes, reason: 'the notes keep their key');
    expect((await service.protection()).damaged, 0);
    await service.stop();
  });
}
