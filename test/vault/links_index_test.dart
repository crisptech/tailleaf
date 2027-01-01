import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:tailleaf/vault/note_file.dart';
import 'package:tailleaf/vault/note_index.dart';
import 'package:tailleaf/vault/note_links.dart';
import 'package:tailleaf/vault/vault.dart';

void main() {
  late Directory temp;
  late Vault vault;

  Vault start() =>
      Vault(Directory(p.join(temp.path, 'notes')), File(p.join(temp.path, 'index.db')))..refresh();

  void write(String path, String text) => File(p.join(temp.path, 'notes', path))
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tailleaf-links-');
    vault = start();
  });
  tearDown(() {
    vault.close();
    temp.deleteSync(recursive: true);
  });

  Set<String> linkedFrom(String path) => {for (final note in vault.linkedFrom(path)) note.path};
  Map<String, int> tags() => {for (final tag in vault.tags()) tag.name: tag.notes};
  Set<String> found(String query) => {for (final note in vault.search(query)) note.path};

  test('linked from', () {
    write('Plan.md', '# The plan\n[[Plan]]');
    write('sub/Plan.md', 'other');
    write('a.md', 'see [[plan]]');
    write('b.md', 'see [[the PLAN|x]] and [[Plan#Day 1]]');
    write('c.md', '[x](sub/Plan.md) ');
    write('d.md', '`[[Plan]]`\n```\n[[Plan]]\n```');
    write('e.md', '[[/Plan.md]]');
    write('What now.md', '# What now?');
    write('f.md', '[[What now?]]');
    write('g.md', '[[New title]]');
    write('long name.md', '# New title');
    vault.refresh();
    expect(linkedFrom('Plan.md'), {'a.md', 'b.md', 'e.md'});
    expect(linkedFrom('sub/Plan.md'), {'c.md'});
    expect(linkedFrom('What now.md'), {'f.md'});
    expect(linkedFrom('long name.md'), {'g.md'});
    expect(linkedFrom('a.md'), isEmpty);
    expect(linkedFrom('nothing.md'), isEmpty);

    // The better match is gone, so the other one is meant now.
    vault.delete('Plan.md');
    expect(linkedFrom('sub/Plan.md'), {'a.md', 'b.md', 'c.md', 'e.md'});
    vault.save(vault.open('a.md'), 'no more');
    vault.delete('c.md');
    expect(linkedFrom('sub/Plan.md'), {'b.md', 'e.md'});
  });

  test('links are looked up as if every note was looked at (random)', () {
    final random = Random(const int.fromEnvironment('SEED') + 8);
    final index = NoteIndex.open(File(p.join(temp.path, 'random.db')));
    const words = ['Plan', 'plan', 'a?b', 'a b', 'sub', 'CON', 'x.md', 'Ö#1', 'ö', 'u: v', 'L' ];
    String word() => words[random.nextInt(words.length)];
    final long = 'long' * 30;
    String name() => switch (random.nextInt(8)) {
          0 => '${word()}/${word()}',
          1 => '/${word()}.md',
          2 => '${word()}#${word()}',
          3 => '${word()} ${word()}',
          4 => long,
          _ => word(),
        };
    final texts = <String, (String, String)>{};
    var links = 0;
    for (var i = 0; i < 600; i++) {
      final file = '${fileNameFor(random.nextBool() ? word() : long)}.md';
      final path = random.nextBool() ? file : '${random.nextBool() ? 'sub' : 'Plan'}/$file';
      if (random.nextInt(5) == 0) {
        texts.remove(path);
        index.remove(path);
      } else {
        final title = random.nextInt(8) == 0 ? long : word();
        final body = [for (var n = random.nextInt(4); n > 0; n--) '[[${name()}]]'].join(' x ');
        texts[path] = (title, body);
        index.put(
            path: path, title: title, snippet: '', modified: i, size: 0, hash: '', body: body);
      }
      final notes = [for (final MapEntry(:key, :value) in texts.entries) (path: key, title: value.$1)];
      final right = {for (final note in notes) note.path: <String>{}};
      for (final MapEntry(:key, :value) in texts.entries) {
        for (final name in mentionsIn(value.$2).links) {
          final meant = noteCalled(name, notes, from: key)?.path;
          if (meant != null && meant != key) right[meant]!.add(key);
        }
      }
      for (final MapEntry(:key, :value) in right.entries) {
        links += value.length;
        expect({for (final note in index.linkedFrom(key)) note.path}, value, reason: '$key in $texts');
      }
    }
    index.close();
    expect(links, greaterThan(1000));
  });

  test('tags are counted by note, whatever the capitals', () {
    write('a.md', '#Food #food #food/cake');
    write('b.md', 'x #food');
    write('c.md', '`#code` #1');
    vault.refresh();
    expect(tags(), {'Food': 2, 'food/cake': 1});
    vault.delete('b.md');
    vault.save(vault.open('c.md'), '#new');
    expect(tags(), {'Food': 1, 'food/cake': 1, 'new': 1});
  });

  test('the count of a tag is what a search for it finds', () {
    write('a.md', '#Food #food/cake');
    write('b.md', '#food/cake/big #foodie');
    write('c.md', '#food #foodie');
    write('d.md', '#x/y');
    vault.refresh();
    expect([for (final tag in vault.tags()) '${tag.name} ${tag.notes}'],
        ['Food 3', 'food/cake 2', 'foodie 2', 'food/cake/big 1', 'x/y 1']);
    for (final tag in vault.tags()) {
      expect(found('#${tag.name} '), hasLength(tag.notes), reason: tag.name);
    }
  });

  test('searching for tags', () {
    write('a.md', 'Apple cake\n#food');
    write('b.md', 'Apple pie\n#food/sweet #old');
    write('c.md', 'Apple tree\n#foot');
    write('d.md', 'The word food');
    vault.refresh();
    expect(found('#food '), {'a.md', 'b.md'});
    expect(found('#FOOD apple'), {'a.md', 'b.md'});
    expect(found('#food cake'), {'a.md'});
    expect(found('apple #foo'), {'a.md', 'b.md', 'c.md'});
    expect(found('#foo '), isEmpty);
    expect(found('#food #old'), {'b.md'});
    expect(found('#'), isEmpty);
    expect(found('food'), {'a.md', 'b.md', 'd.md'});
    expect(vault.search('#food ').first.snippet, isNot(contains('\x01')));
  });

  test('an index from 0.9.0 learns links and tags without reading the notes again', () {
    write('a.md', '# A\n[[B|The b]] #x');
    write('b.md', 'B');
    vault.refresh();
    final right = vault.list().firstWhere((note) => note.path == 'a.md').snippet;
    expect(right, 'The b #x');
    vault.close();
    sqlite3.open(p.join(temp.path, 'index.db'))
      ..execute('DROP TABLE links; DROP TABLE tags; '
          "UPDATE notes SET snippet = '[[B|The b]] #x' WHERE path = 'a.md'; "
          'PRAGMA user_version = 5')
      ..close();
    final index = NoteIndex.open(File(p.join(temp.path, 'index.db')));
    expect(index.linkedFrom('b.md').single.snippet, right);
    expect(index.tags().single, (name: 'x', notes: 1));
    index.close();
    vault = start();
  });
}
