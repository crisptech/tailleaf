import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/vault/note_file.dart';
import 'package:tailleaf/vault/note_index.dart';
import 'package:tailleaf/vault/vault.dart';
import 'package:tailleaf/vault/vault_service.dart';

void main() {
  late Directory temp;
  late Directory root;
  late File index;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tailleaf_test');
    root = Directory(p.join(temp.path, 'notes'));
    index = File(p.join(temp.path, 'data', 'index.db'));
  });
  tearDown(() => temp.deleteSync(recursive: true));

  File at(String path) => File(p.join(root.path, path));

  Vault openVault() {
    final vault = Vault(root, index);
    addTearDown(vault.close);
    return vault;
  }

  test('the guard stops a test that touches a real notes folder', () {
    final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME']!;
    expect(() => File(p.join(home, 'Documents', 'Tailleaf', 'a.md')), throwsStateError);
  });

  group('file contents', () {
    test('5,000 random files come back byte for byte', () {
      final random = Random(5);
      const pieces = ['a', 'é', '😀', ' ', '\n', '\r\n', '\r', '\t', '# ', '\u00A0', '\uFEFF'];
      for (var i = 0; i < 5000; i++) {
        final bytes = [
          if (random.nextInt(4) == 0) ...[0xEF, 0xBB, 0xBF],
          ...utf8.encode([
            for (var n = random.nextInt(12); n > 0; n--) pieces[random.nextInt(pieces.length)],
          ].join()),
        ];
        expect(NoteText.decode(bytes).encode(), bytes, reason: '$bytes');
      }
    });

    test('editing keeps Windows line breaks', () {
      final note = NoteText.decode(utf8.encode('one\r\ntwo\r\n'));
      expect(note.text, 'one\ntwo\n');
      expect(utf8.decode(note.withText('one\nnew\ntwo\n').encode()), 'one\r\nnew\r\ntwo\r\n');
    });

    test('a file that is not text is refused and left alone', () {
      final vault = openVault();
      at('odd.md').writeAsBytesSync([0xFF, 0xFE, 0x00, 0x41]);
      vault.refresh();
      expect(vault.list().single.title, 'odd');
      expect(() => vault.open('odd.md'), throwsA(isA<VaultException>()));
      expect(at('odd.md').readAsBytesSync(), [0xFF, 0xFE, 0x00, 0x41]);
    });
  });

  test('titles and snippets leave the Markdown out', () {
    expect(
      describe('\n# Big **plan**\n\n---\n- [ ] call [Sam](http://x)\n> and `write`', 'x'),
      (title: 'Big plan', snippet: 'call Sam \u00B7 and write'),
    );
    expect(describe('  \n\n', 'File name'), (title: 'File name', snippet: ''));
    expect(describe('snake_case stays', '').title, 'snake_case stays');
    expect(describe('T\n| a \\| b | **c** |\n|:-:|---|\n|  | d |\nx | y', '').snippet,
        'a | b \u00B7 c \u00B7 d \u00B7 x | y');
    expect(describe('T\nCellar key\nWho reads it?\nName', '').snippet,
        'Cellar key \u00B7 Who reads it? Name');
  });

  test('file names are safe on Windows', () {
    final cases = {
      'Plan: a/b?': 'Plan a b',
      'con': 'con note',
      'COM1.txt': 'COM1.txt note',
      '...': 'Untitled',
      'ends with dots..': 'ends with dots',
      '.hidden': 'hidden',
      '日本語 ノート': '日本語 ノート',
    };
    for (final MapEntry(key: title, value: name) in cases.entries) {
      expect(fileNameFor(title), name);
    }
    final long = fileNameFor('${'a' * 79}😀');
    expect(long, 'a' * 79);
  });

  group('notes', () {
    test('create, save, name, open, list', () {
      final vault = openVault();
      var note = vault.create('# Shopping');
      expect(note.path, 'Untitled.md');
      note = vault.save(note, '# Shopping\n\nmilk').note;
      note = vault.nameAfterTitle(note);
      expect(note.path, 'Shopping.md');
      expect(at('Shopping.md').readAsStringSync(), '# Shopping\n\nmilk');
      expect(at('Untitled.md').existsSync(), isFalse);
      expect(vault.open('Shopping.md').content.text, '# Shopping\n\nmilk');
      final row = vault.list().single;
      expect((row.path, row.title, row.snippet), ('Shopping.md', 'Shopping', 'milk'));

      // The name is given once and then stays.
      note = vault.nameAfterTitle(vault.save(note, '# Other').note);
      expect(note.path, 'Shopping.md');
      // A second note with the same title gets its own file.
      expect(vault.nameAfterTitle(vault.create('Shopping')).path, 'Shopping 2.md');
    });

    test('saving unchanged text does not write the file', () {
      final vault = openVault();
      final note = vault.create('same');
      final old = DateTime(2020);
      at(note.path).setLastModifiedSync(old);
      vault.save(note, 'same');
      expect(at(note.path).lastModifiedSync(), old);
    });

    test('a change by another program is never overwritten', () {
      final vault = openVault();
      final note = vault.create('start');
      at(note.path).writeAsStringSync('theirs');
      // Going on typing goes into the same file, without another mark.
      final first = vault.save(note, 'mine').note;
      expect(first.content.text, 'mine\n> *Also changed in another program:*\n> theirs');
      expect(at(note.path).readAsStringSync(), first.content.text);
      final second = vault.save(first, 'mine too\n> theirs').note;
      expect(at(note.path).readAsStringSync(), 'mine too\n> theirs');
      expect(second.path, note.path);
      expect(root.listSync().length, 1);
    });

    test('a file that is no longer text gets a copy beside it', () {
      final vault = openVault();
      final note = vault.create('start');
      at(note.path).writeAsBytesSync([0xFF, 0xFE, 0x00]);
      final result = vault.save(note, 'mine');
      expect(result.conflict, 'Untitled (my copy).md');
      expect(at(result.conflict!).readAsStringSync(), 'mine');
      expect(at(note.path).readAsBytesSync(), [0xFF, 0xFE, 0x00]);
    });

    test('text of a note that was deleted elsewhere is kept', () {
      final vault = openVault();
      final note = vault.create('start');
      at(note.path).deleteSync();
      final result = vault.save(note, 'still here');
      expect(at(result.note.path).readAsStringSync(), 'still here');
    });

    test('search results show no Markdown', () {
      final vault = openVault();
      at('one.md').writeAsStringSync('# One\n\n- [ ] rye\n\n> Plant the **garlic** soon');
      vault.refresh();
      final found = vault.search('garlic').single.snippet;
      expect(found, contains('rye \u00B7 Plant the garlic soon'));
      expect(found, isNot(matches(RegExp(r'[>*#\[]'))));
    });

    test('search says which words it found, near the start of the excerpt', () {
      final vault = openVault();
      at('one.md').writeAsStringSync('# Crème plan\n\nThe wall is wide and the oven sits far from the '
          'left side. The snake_case oak board, Oaks and **OAK**.');
      vault.refresh();
      List<String> marked(NoteSummary n, String text) => [for (final m in n.foundIn(text)) m[0]!];
      final oak = vault.search('oak').single;
      expect(marked(oak, oak.snippet), ['oak', 'Oaks', 'OAK']);
      expect(marked(oak, oak.title), isEmpty);
      expect(oak.snippet.indexOf('oak'), lessThan(24));
      expect(oak.snippet, startsWith('\u2026 '));
      expect(oak.snippet, contains('snake_case oak board, Oaks and OAK.'));
      final plan = vault.search('creme pl').single;
      expect(marked(plan, plan.title), ['Crème', 'plan']);
      expect(vault.list().single.found, isEmpty);
    });

    test('the trash lists the last deleted note first, and knows where it was', () {
      final vault = openVault();
      Directory(p.join(root.path, 'work')).createSync();
      File(p.join(root.path, 'work', 'old.md')).writeAsStringSync('Old\n\nmore');
      File(p.join(root.path, 'new.md')).writeAsStringSync('New');
      File(p.join(root.path, 'empty.md')).writeAsStringSync(' ');
      vault.refresh();
      vault.delete('empty.md');
      vault.delete('new.md');
      sleep(const Duration(milliseconds: 5));
      vault.delete('work/old.md');
      final trash = vault.trash();
      expect([for (final n in trash) (n.title, n.from)], [('Old', 'work/old.md'), ('New', 'new.md')]);
      expect(vault.restore(trash.first.path, trash.first.from), 'work/old.md');
      expect(vault.trash().single.title, 'New');
      // Put there by hand, or the index was lost.
      File(p.join(root.path, '.trash', 'other.md')).writeAsBytesSync([0xFF, 0xFE]);
      expect(vault.trash().map((n) => (n.title, n.from)), contains(('other', 'other.md')));
    });

    test('deleting goes to the trash and can be undone', () {
      final vault = openVault();
      final note = vault.nameAfterTitle(vault.create('Keep me'));
      final trashed = vault.delete(note.path);
      expect(vault.list(), isEmpty);
      expect(at(trashed).readAsStringSync(), 'Keep me');
      vault.refresh();
      expect(vault.list(), isEmpty, reason: 'the trash is not listed');
      expect(vault.restore(trashed, note.path), 'Keep me.md');
      expect(vault.list().single.title, 'Keep me');
      expect(vault.search('keep').single.path, 'Keep me.md');
    });

    test('paths cannot leave the notes folder', () {
      final vault = openVault();
      File(p.join(temp.path, 'secret.md')).writeAsStringSync('x');
      for (final path in ['../secret.md', '..\\secret.md', p.join(temp.path, 'secret.md')]) {
        if (!Platform.isWindows && path.contains(r'\')) continue;
        expect(() => vault.open(path), throwsA(isA<VaultException>()), reason: path);
      }
    });
  });

  group('index', () {
    test('finds files that were added, changed and removed', () {
      final vault = openVault();
      Directory(p.join(root.path, 'work', 'deep')).createSync(recursive: true);
      Directory(p.join(root.path, '.obsidian')).createSync();
      at('a.md').writeAsStringSync('Alpha');
      at('work/deep/b.md').writeAsStringSync('Beta');
      at('.obsidian/c.md').writeAsStringSync('settings');
      at('picture.png').writeAsBytesSync([1]);
      expect(vault.refresh(), isTrue);
      expect(vault.list().map((n) => n.path).toSet(), {'a.md', 'work/deep/b.md'});
      expect(vault.refresh(), isFalse);

      at('a.md').writeAsStringSync('Alpha changed');
      at('work/deep/b.md').deleteSync();
      expect(vault.refresh(), isTrue);
      expect(vault.list().single.title, 'Alpha changed');
      expect(vault.search('beta'), isEmpty);
    });

    test('searches words in any order, unfinished, without accents', () {
      final vault = openVault();
      vault
        ..create('Café plan\n\nMeet at the river')
        ..create('Other\n\nriver bank café')
        ..create('100% "quoted" (odd) AND OR * text');
      expect(vault.search('cafe riv').length, 2);
      expect(vault.search('CAFÉ').first.title, 'Café plan', reason: 'titles count more');
      expect(vault.search('nothing'), isEmpty);
      for (final odd in ['"', '*', 'AND', '(odd', '"quoted"', "' OR 1=1", '-', 'a:b', '%']) {
        vault.search(odd);
      }
      expect(vault.search('AND OR').single.title, startsWith('100%'));
    });

    test('a damaged index is built again', () {
      Vault(root, index)
        ..create('Survivor')
        ..close();
      for (final suffix in ['-wal', '-shm']) {
        final file = File('${index.path}$suffix');
        if (file.existsSync()) file.deleteSync();
      }
      index.writeAsStringSync('this is not a database, not at all, ' * 200);
      final vault = openVault()..refresh();
      expect(vault.list().single.title, 'Survivor');
    });

    test('a missing folder does not empty the list', () {
      final vault = openVault()..create('Here');
      root.renameSync('${root.path}-away');
      expect(vault.refresh, throwsA(isA<VaultException>()));
      expect(vault.list().length, 1);
    });
  });

  test('killing the app while it saves never damages a note (12 kills)', () async {
    root.createSync();
    final file = at('note.md')..writeAsStringSync('a' * 200000);
    final flutter = Platform.environment['FLUTTER_ROOT']!;
    final bin = p.join(flutter, 'bin', 'cache', 'dart-sdk', 'bin');
    final exe = Platform.isWindows ? '.exe' : '';
    final dart = p.join(bin, 'dart$exe');
    // Not dart itself: that starts this one, which would survive the kill.
    final vm = p.join(bin, 'dartvm$exe');
    final program = p.join(temp.path, 'writer.dill');
    final compiled = await Process.run(
        dart, ['compile', 'kernel', 'test/vault/crash_writer.dart', '-o', program]);
    expect(compiled.exitCode, 0, reason: '${compiled.stderr}');

    final random = Random(2);
    final seen = <int>{};
    await Future.wait([
      for (var lane = 0; lane < 3; lane++)
        () async {
          final target = lane == 0 ? file : (file.copySync(at('note$lane.md').path));
          for (var i = 0; i < 4; i++) {
            final process = await Process.start(vm, [program, target.path]);
            await process.stdout.first;
            await Future<void>.delayed(Duration(milliseconds: 60 + random.nextInt(200)));
            process.kill(ProcessSignal.sigkill);
            await process.exitCode;
            final bytes = target.readAsBytesSync();
            expect(bytes.length, 200000);
            expect(bytes.toSet().length, 1, reason: 'old and new were mixed');
            seen.add(bytes.first);
          }
        }(),
    ]);
    expect(seen.length, greaterThan(1), reason: 'nothing was saved');
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('the service saves in order and notices other programs', () async {
    final service = await VaultService.start(root: root.path, indexFile: index.path);
    var note = await service.create('');
    for (var i = 0; i < 20; i++) {
      note = (await service.save(note, 'version $i')).note;
    }
    expect(at(note.path).readAsStringSync(), 'version 19');
    await expectLater(service.open('missing.md'), throwsA(isA<VaultException>()));

    final change = service.changes.first.timeout(const Duration(seconds: 10));
    at('from outside.md').writeAsStringSync('Hello');
    await change;
    expect((await service.search('hello')).single.path, 'from outside.md');
    await service.stop();
  });
}
