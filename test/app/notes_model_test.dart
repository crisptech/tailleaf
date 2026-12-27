import 'dart:io';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/app/notes_model.dart';
import 'package:tailleaf/vault/vault.dart';

import 'direct_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late Directory root;
  late DirectStore store;
  late NotesModel model;

  void begin() {
    temp = Directory.systemTemp.createTempSync('tailleaf_test');
    root = Directory(p.join(temp.path, 'notes'));
    store = DirectStore(Vault(root, File(p.join(temp.path, 'index.db'))));
    model = NotesModel(store);
  }

  void end() {
    model.dispose();
    temp.deleteSync(recursive: true);
  }

  File at(String path) => File(p.join(root.path, path));
  void type(String text) => model.session!.controller.text = text;
  Map<String, String> files() => {
        for (final file in root.listSync(recursive: true).whereType<File>())
          p.relative(file.path, from: root.path).replaceAll(r'\', '/'): file.readAsStringSync(),
      };

  test('a new note gets a file once there is text, named after its title', () async {
    begin();
    addTearDown(end);
    await model.start();
    await model.startNote();
    expect(files(), isEmpty);
    type('# Groceries\n\nmilk');
    expect(await model.closeNote(), isTrue);
    expect(files(), {'Groceries.md': '# Groceries\n\nmilk'});
    expect(model.notes.single.title, 'Groceries');
  });

  test('a note is named once its first words are finished', () async {
    begin();
    addTearDown(end);
    await model.start();
    await model.startNote();
    void typeAt(String text) => model.session!.controller.value =
        TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
    typeAt('---\negg');
    await model.save();
    expect(files().keys, ['Untitled.md']);
    typeAt('---\neggs\n');
    await model.save();
    expect(files().keys, ['eggs.md']);
  });

  test('an empty new note leaves nothing in the list', () async {
    begin();
    addTearDown(end);
    await model.start();
    await model.startNote();
    type('x');
    await model.save();
    expect(model.notes.length, 1);
    type('');
    await model.closeNote();
    expect(model.notes, isEmpty);
  });

  test('a note that cannot be saved is never left', () async {
    begin();
    addTearDown(end);
    root.createSync();
    at('other.md').writeAsStringSync('Other');
    await model.start();
    await model.startNote();
    type('precious');
    store.broken = true;
    expect(await model.closeNote(), isFalse);
    await model.open('other.md');
    await model.startNote();
    expect(model.session!.controller.text, 'precious');
    expect(model.saveError, 'The disk is full.');
    store.broken = false;
    await model.open('other.md');
    expect(model.session!.controller.text, 'Other');
    expect(files()['precious.md'], 'precious');
  });

  test('an outside change shows up, and unsaved text stays', () async {
    begin();
    addTearDown(end);
    root.createSync();
    at('a.md').writeAsStringSync('one');
    await model.start(lastOpen: 'a.md');
    expect(model.session!.controller.text, 'one');

    at('a.md').writeAsStringSync('one, changed outside');
    store.otherProgram();
    await pumpEventQueue();
    expect(model.session!.controller.text, 'one, changed outside');

    type('typed here');
    at('a.md').writeAsStringSync('changed outside once more');
    store.otherProgram();
    await pumpEventQueue();
    await model.save();
    final text = files().values.single;
    expect(text, stringContainsInOrder(['typed here', 'changed outside once more']));
    expect(model.session!.controller.text, text);
  });

  test('text typed while a note is being left, saved or deleted is kept', () async {
    begin();
    addTearDown(end);
    root.createSync();
    at('b.md').writeAsStringSync('B');
    for (final (i, leave) in [
      () => model.open('b.md'),
      () => model.startNote(),
      () => model.closeNote(),
      () => model.delete(model.session!.note!.path),
    ].indexed) {
      at('a$i.md').writeAsStringSync('A$i');
      await model.start();
      await model.open('a$i.md');
      final editing = model.session!.controller;
      var late = 0;
      store.meanwhile = () {
        if (late < 3 && identical(model.session?.controller, editing)) {
          editing.text = 'late $i.${++late}';
        }
      };
      await leave();
      store.meanwhile = null;
      await model.closeNote();
      expect(files().values, contains('late $i.$late'), reason: 'case $i');
      expect(late, greaterThan(0));
    }
  });

  test('a change from another device joins what is being typed', () async {
    begin();
    addTearDown(end);
    root.createSync();
    at('a.md').writeAsStringSync('one\ntwo\nthree');
    await model.start();
    await model.open('a.md');
    final editing = model.session!.controller;
    editing.value = const TextEditingValue(
        text: 'one\ntwo\nthree typed', selection: TextSelection.collapsed(offset: 19));
    at('a.md').writeAsStringSync('zero\none\ntwo\nthree');
    store.otherProgram();
    await pumpEventQueue();
    expect(editing.text, 'zero\none\ntwo\nthree typed');
    expect(editing.selection.baseOffset, 24, reason: 'the cursor stays at its word');
    await model.save();
    expect(files(), {'a.md': 'zero\none\ntwo\nthree typed'});
    // The file changes, but the app hears of it only by saving.
    editing.text = 'zero\none\ntwo\nthree typed more';
    at('a.md').writeAsStringSync('ZERO\none\ntwo\nthree typed');
    await model.save();
    expect(editing.text, 'ZERO\none\ntwo\nthree typed more');
    expect(files(), {'a.md': 'ZERO\none\ntwo\nthree typed more'});
  });

  test('a note that is deleted elsewhere closes, unless something was typed', () async {
    begin();
    addTearDown(end);
    root.createSync();
    at('a.md').writeAsStringSync('a');
    at('b.md').writeAsStringSync('b');
    await model.start();
    await model.open('a.md');
    at('a.md').deleteSync();
    store.otherProgram();
    await pumpEventQueue();
    expect(model.session, isNull);
    await model.open('b.md');
    type('b typed');
    at('b.md').deleteSync();
    store.otherProgram();
    await pumpEventQueue();
    await model.closeNote();
    expect(files(), {'b.md': 'b typed'});
  });

  test('2,000 random steps lose no text', () async {
    begin();
    addTearDown(end);
    final random = Random(7);
    await model.start();
    // What must exist in some file: every text, typed here or written from
    // outside, until it is replaced by typing over it on screen.
    final must = <String>{};
    final texts = RegExp(r'(text|outside) \d+');
    Set<String> of(String text) => {for (final m in texts.allMatches(text)) m[0]!};
    var count = 0;
    var conflicts = 0;
    for (var i = 0; i < 2000; i++) {
      final paths = [for (final note in model.notes) note.path];
      switch (random.nextInt(8)) {
        case 0 when paths.length < 40:
          await model.startNote();
        case 1 when paths.isNotEmpty:
          await model.open(paths[random.nextInt(paths.length)]);
        case 2:
          await model.save();
        case 3 when model.session?.note != null && random.nextInt(4) == 0:
          // Another program replaces the open note while text is unsaved.
          if (!model.session!.dirty) continue;
          final outside = 'outside ${count++}';
          at(model.session!.note!.path).writeAsStringSync(outside);
          must.add(outside);
          conflicts++;
          store.otherProgram();
          await model.save();
        case _ when model.session != null:
          final text = 'text ${count++}\nline';
          must.removeAll(of(model.session!.controller.text));
          type(text);
          must.addAll(of(text));
      }
      if (i % 100 == 99) {
        await model.closeNote();
        final all = of(files().values.join('\n'));
        expect(must.difference(all), isEmpty, reason: 'step $i');
      }
    }
    expect(conflicts, greaterThan(5));
    expect(must.length, greaterThan(20));
  });
}
