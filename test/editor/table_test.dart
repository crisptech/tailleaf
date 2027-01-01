import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tailleaf/design/theme.dart';
import 'package:tailleaf/editor/format_bar.dart';
import 'package:tailleaf/editor/markdown_controller.dart';
import 'package:tailleaf/editor/markdown_parser.dart';
import 'package:tailleaf/editor/note_editor.dart';
import 'package:tailleaf/editor/paragraph_painter.dart';
import 'package:tailleaf/editor/note_lines.dart';

import 'note_lines_test.dart' show Hands;

const seed = int.fromEnvironment('SEED', defaultValue: 1);

/// A text with `^` for the cursor, or two of them around what is selected.
TextEditingValue at(String marked) {
  final a = marked.indexOf('^'), b = marked.lastIndexOf('^');
  return TextEditingValue(
    text: marked.replaceAll('^', ''),
    selection: TextSelection(baseOffset: a, extentOffset: a == b ? a : b - 1),
  );
}

String show(TextEditingValue value) {
  final s = value.selection;
  final text = value.text.replaceRange(s.end, s.end, '^');
  return s.isCollapsed ? text : text.replaceRange(s.start, s.start, '^');
}

/// The tables of a text: the cells of each, by row.
List<List<List<String>>> tables(String text) {
  final lines = NoteLines.of(text);
  final found = <List<List<String>>>[];
  for (var i = 0; i < lines.parsed.length; i++) {
    final p = lines.parsed[i];
    if (p.kind == LineKind.tableHead) found.add([]);
    if (p.kind != LineKind.tableHead && p.kind != LineKind.tableRow) continue;
    found.last.add([
      for (final cell in p.cells)
        text.substring(lines.starts[i] + cell.start, lines.starts[i] + cell.end),
    ]);
  }
  return found;
}

void main() {
  const t = '| a | b |\n|---|---|\n';

  group('the rules of GitHub', () {
    test('example 198: a table', () {
      expect(tables('| foo | bar |\n| --- | --- |\n| baz | bim |'), [
        [['foo', 'bar'], ['baz', 'bim']],
      ]);
    });

    test('example 199: no outer bars, and how columns line up', () {
      const text = '| abc | defghi |\n:-: | -----------:\nbar | baz';
      expect(tables(text), [
        [['abc', 'defghi'], ['bar', 'baz']],
      ]);
      expect(NoteLines.of(text).parsed[2].aligns, [CellAlign.center, CellAlign.right]);
    });

    test('example 200: a bar in a cell', () {
      const text = '| f\\|oo  |\n| ------ |\n| b `\\|` az |\n| b **\\|** im |';
      expect(tables(text), [
        [['f\\|oo'], ['b `\\|` az'], ['b **\\|** im']],
      ]);
      final lines = NoteLines.of(text);
      expect(lines.visible(0), 'f|oo');
      expect(lines.visible(3), 'b | im');
    });

    test('example 201: another block ends it', () {
      const text = '| abc | def |\n| --- | --- |\n| bar | baz |\n> bar';
      expect(tables(text).single.length, 2);
      expect(NoteLines.of(text).parsed.last.kind, LineKind.quote);
    });

    test('example 202: an empty line ends it. A line without a bar does too, unlike there', () {
      const text = '| abc | def |\n| --- | --- |\n| bar | baz |\nbar\n\nbar';
      expect(tables(text).single.length, 2);
    });

    test('example 203: the head must have as many cells', () {
      expect(tables('| abc | def |\n| --- |\n| bar |'), isEmpty);
    });

    test('example 204: rows may have fewer. Those with more show them, unlike there', () {
      expect(tables('| abc | def |\n| --- | --- |\n| bar |\n| bar | baz | boo |'), [
        [['abc', 'def'], ['bar'], ['bar', 'baz', 'boo']],
      ]);
    });

    test('example 205: no rows', () {
      expect(tables('| abc | def |\n| --- | --- |'), [
        [['abc', 'def']],
      ]);
    });

    test('not in code, and not for a rule', () {
      expect(tables('```\n| a |\n|---|\n```'), isEmpty);
      expect(tables('a\n---\nb'), isEmpty);
      expect(tables('a | b\n---\nc | d'), isEmpty);
    });

    test('marks stay in their cell', () {
      final lines = NoteLines.of('| a **b | c** |\n|---|---|\n| **x** | `y` |');
      expect(lines.parsed[0].pairs, isEmpty);
      expect(lines.parsed[2].pairs.length, 2);
    });
  });

  void check(String name, Map<String, String> cases, void Function(Hands hands) act) {
    for (final MapEntry(key: before, value: after) in cases.entries) {
      test('$name: ${before.replaceAll('\n', '/')}', () {
        final hands = Hands(at(before));
        act(hands);
        expect(show(hands.editor.value), after);
      });
    }
  }

  check('the cursor stands in a cell', {
    '^$t': '| ^a | b |\n|---|---|\n',
    '| a | b ^|\n|---|---|\n': '| a | b^ |\n|---|---|\n',
    '| a | b |\n|-^--|---|\n': '| a | b^ |\n|---|---|\n',
    '$t| ^ |  |': '$t| ^ |  |',
    '$t|  |^  |': '$t|  | ^ |',
    '| a **^b** | c |\n|---|---|': '| a ^**b** | c |\n|---|---|',
    '| a     ^  | c |\n|---|---|': '| a^       | c |\n|---|---|',
  }, (_) {});

  check('typing', {
    '$t| ^ |  |': '$t| x^ |  |',
    '$t||^|': '$t||x^|',
    '$t| a^ | b |': '$t| ax^ | b |',
    '$t| ^a b^ | c |': '$t| x^ | c |',
    '$t| ^a | b^ |': '$t| x^ |  |',
    '$t| a | ^b |\n| c | d^ |\ne': '$t| a | x^ |\ne',
    'ab^cd\n${t}e^f': 'abx^f',
  }, (hands) => hands.type('x'));

  check('typing a bar, a backslash and line breaks', {
    '$t| a^ | b |': '$t| a\\|\\\\\\| c d^ | b |',
    '$t|a^|b|': '$t| a\\|\\\\\\| c d^ |b|',
  }, (hands) {
    hands.typeEach('|\\\\|');
    hands.type(' c\nd');
  });

  test('a backslash at the end does not swallow the bar behind it', () {
    final hands = Hands(at('$t|a^|b|'))..type('\\');
    expect(tables(hands.editor.text).single.last.length, 2);
    expect(hands.editor.text, contains('a\\ |b'));
  });

  check('a space at the end stays while typing goes on', {
    '$t| a^ | b |': '$t| a b^ | b |',
    '$t| ^ | b |': '$t| b^ | b |',
  }, (hands) => hands.typeEach(' b'));

  check('Enter', {
    '| ^a | b |\n|---|---|\n| c | d |': '| a | b |\n|---|---|\n| c^ | d |',
    '$t| a | b^ |\n| c | d |': '$t| a | b |\n| c | d^ |',
    '$t| a | b^ |': '$t| a | b |\n| ^ |  |',
    '| a | b^ |\n|---|---|': '| a | b |\n|---|---|\n| ^ |  |',
    '$t| a | b |\n| ^ |  |': '$t| a | b |\n\n^',
    '$t| a | b |\n|  | ^ |\n\nx': '$t| a | b |\n\n^\nx',
  }, (hands) {
    // The first case stands at the start of the note, where Enter makes room above.
    if (hands.editor.selection.start == 2 && hands.editor.text.endsWith('| c | d |')) {
      hands.editor.selection = const TextSelection.collapsed(offset: 3);
    }
    hands.type('\n');
  });

  check('Enter before the first letter of a note that begins with a table', {
    '| ^a | b |\n|---|---|': '^\n| a | b |\n|---|---|',
  }, (hands) => hands.type('\n'));

  check('Backspace', {
    '$t| ab^ | c |': '$t| a^ | c |',
    '$t| a^ | c |': '$t| ^ | c |',
    '$t| ^a | c |': '| a | b^ |\n|---|---|\n| a | c |',
    '$t| a | ^c |': '$t| a^ | c |',
    '$t| a | b |\n|  | ^ |\nx': '$t| a | b^ |\nx',
    '$t| a | b |\n^': '$t| a | b^ |',
    '$t| a | b |\n^x': '$t| a | b^ |\nx',
    'x\n| ^a | b |\n|---|---|': 'x^\n| a | b |\n|---|---|',
    '\n| ^a | b |\n|---|---|': '| ^a | b |\n|---|---|',
    '| ^a | b |\n|---|---|': '| ^a | b |\n|---|---|',
    '$t| a\\|^ | c |': '$t| a^ | c |',
    '$t| **a**^ | c |': '$t| ^ | c |',
  }, (hands) => hands.backspace());

  check('Delete', {
    '$t| ^ab | c |': '$t| ^b | c |',
    '$t| ab^ | c |': '$t| ab^ | c |',
    '$t| a | b^ |\nx': '$t| a | b^ |\nx',
    '$t| a | b^ |\n\nx': '$t| a | b^ |\nx',
    'x^\n$t': 'x^\n$t',
    '^\n$t': '| ^a | b |\n|---|---|\n',
  }, (hands) => hands.delete());

  check('deleting a selection', {
    '$t| ^a | b^ |\n| c | d |': '$t| ^ |  |\n| c | d |',
    '$t| ^a | b |\n| c | d^ |\n| e | f |': '| a | b^ |\n|---|---|\n| e | f |',
    '$t| a | ^b |\n| c^ | d |': '$t| a | ^ |\n|  | d |',
    '$t| **a^a** | **bb^b** |': '$t| **a**^ | **b** |',
    'x^y\n$t| a | b |\nz^w': 'x^w',
    'x^y\n$t| a^ | b |': 'x^\n|  |  |\n|---|---|\n|  | b |',
    '^$t| a | b |^\nx': '^\nx',
    '$t| a | ^b |\nx^y': '$t| a | ^ |\ny',
  }, (hands) => hands.delete());

  check('bold', {
    '$t| ^aa^ | b |': '$t| ^**aa**^ | b |',
    '$t| a^a | b |': '$t| **a^a** | b |',
    '$t| **a^a** | b |': '$t| a^a | b |',
  }, (hands) => hands.editor.toggleMark(Mark.bold));

  check('bold for what is typed next', {
    '$t| ^ | b |': '$t| **xy**^ | b |',
  }, (hands) {
    hands.editor.toggleMark(Mark.bold);
    hands.typeEach('xy');
    hands.editor.selection = hands.editor.selection;
    hands.editor.toggleMark(Mark.bold);
  });

  test('a table typed by hand', () {
    final hands = Hands(const TextEditingValue(selection: TextSelection.collapsed(offset: 0)))
      ..typeEach('| a | b |\n|---|---|');
    expect(tables(hands.editor.text), hasLength(1));
    expect(hands.editor.lineKind, LineKind.text, reason: 'the line is still written');
    hands.typeEach('\nc');
    expect(show(hands.editor.value), '$t| c^ |  |');
    hands.editor.moveCell(1);
    hands.typeEach('d\n');
    expect(show(hands.editor.value), '$t| c | d |\n| ^ |  |');
  });

  test('the cells one after the other', () {
    final hands = Hands(at('^$t| c |\n| e | f |'));
    final seen = <String>[];
    for (var i = 0; i < 8; i++) {
      final cell = hands.editor.lines.cellAt(hands.editor.selection.start)!;
      final line = hands.editor.lines.lineAt(hands.editor.selection.start);
      seen.add(hands.editor.text.substring(
          hands.editor.lines.starts[line] + cell.start, hands.editor.lines.starts[line] + cell.end));
      hands.editor.moveCell(1);
    }
    expect(seen, ['a', 'b', 'c', '', 'e', 'f', '', '']);
    expect(tables(hands.editor.text).single.map((row) => row.length), [2, 2, 2, 2, 2]);
    for (var i = 0; i < 12; i++) {
      hands.editor.moveCell(-1);
    }
    expect(hands.editor.selection.start, 3);
  });

  group('commands', () {
    check('add table', {
      '^': '| ^ |  |\n|---|---|\n|  |  |\n',
      'x^': 'x\n\n| ^ |  |\n|---|---|\n|  |  |\n',
      'x\n\n^\n\ny': 'x\n\n| ^ |  |\n|---|---|\n|  |  |\n\ny',
      'x\n^y': 'x\n\n| ^ |  |\n|---|---|\n|  |  |\n\ny',
      '$t| c^ | d |\ny': '$t| c | d |\n\n| ^ |  |\n|---|---|\n|  |  |\n\ny',
    }, (hands) => hands.editor.addTable());

    check('add row', {
      '| a^ | b |\n|---|---|\n| c | d |': '$t| ^ |  |\n| c | d |',
      '$t| c^ | d |\nx': '$t| c | d |\n| ^ |  |\nx',
    }, (hands) => hands.editor.addRow());

    check('remove row', {
      '$t| c^ | d |\n| e | f |': '| a | b^ |\n|---|---|\n| e | f |',
      '| a^ | b |\n|---|---|\n| c | d |': '| a^ | b |\n|---|---|\n| c | d |',
    }, (hands) => hands.editor.removeRow());

    check('add column', {
      'a^ | b\n:-- | --:\nc | d | e': '| a | ^ | b |\n| :-- | --- | --: |\n| c |  | d | e |',
    }, (hands) => hands.editor.addColumn());

    check('remove column', {
      '$t| c | d^ |\n| e |': '| a |\n| --- |\n| c^ |\n| e |',
      '| a^ |\n|---|': '| a^ |\n|---|',
    }, (hands) => hands.editor.removeColumn());

    check('remove table', {
      'x\n$t| c | d^ |\ny': 'x\n^\ny',
    }, (hands) => hands.editor.removeTable());

    test('a picture goes below the table', () {
      final hands = Hands(at('$t| c^ | d |\n| e | f |\nx'));
      hands.editor.addPictures(['P']);
      expect(hands.editor.text, '$t| c | d |\n| e | f |\nP\nx');
    });
  });

  const words = ['a', 'bc', 'd e', '**f**', '`g`', 'h\\|i', '[j](http://k.l)', '', '', '*m* n',
    '[[o p]]', r'[[q\|r s]]', '#t'];
  String note(Random random) {
    final out = StringBuffer();
    final blocks = 1 + random.nextInt(4);
    for (var i = 0; i < blocks; i++) {
      if (random.nextInt(3) == 0) {
        out.write(['text\n', '\n', '- item\n', '# head\n', '**bold** text\n'][random.nextInt(5)]);
        continue;
      }
      final columns = 1 + random.nextInt(3);
      final bars = columns == 1 || random.nextInt(4) > 0;
      String row(String Function() cell) {
        final cells = [for (var i = 0; i < columns; i++) cell()];
        if (!bars) return '${cells.map((c) => c.isEmpty ? 'z' : c).join(' | ')}\n';
        return random.nextBool() ? '| ${cells.join(' | ')} |\n' : '|${cells.join('|')}|\n';
      }

      out
        ..write(row(() => words[random.nextInt(words.length)]))
        ..write(row(() => ['---', ':-:', '--:'][random.nextInt(3)]));
      for (var n = random.nextInt(4); n > 0; n--) {
        out.write(row(() => words[random.nextInt(words.length)]));
      }
      out.write('\n');
    }
    final text = out.toString();
    return text.substring(0, text.length - 1);
  }

  int place(Random random, String text) => random.nextInt(text.length + 1);

  test('every arrow key moves, and both ways go to the same places (500 notes)', () {
    final random = Random(seed + 10);
    for (var i = 0; i < 500; i++) {
      final text = note(random);
      final hands = Hands(
          TextEditingValue(text: text, selection: const TextSelection.collapsed(offset: 0)));
      final there = [hands.editor.selection.start];
      while (true) {
        final before = hands.editor.selection.start;
        hands.arrow(1);
        if (hands.editor.selection.start == before) break;
        expect(hands.editor.selection.start, greaterThan(before));
        there.add(hands.editor.selection.start);
      }
      final lines = NoteLines.of(text);
      expect(there.last, lines.settle(text.length), reason: text);
      // Each visible letter, each cell and each line was passed.
      var places = 0;
      for (var k = 0; k < lines.parsed.length; k++) {
        final p = lines.parsed[k];
        if (p.kind == LineKind.tableRule) continue;
        places += lines.visible(k).length + (p.cells.isEmpty ? 1 : p.cells.length);
      }
      expect(there.length, places, reason: show(hands.editor.value));
      final back = [hands.editor.selection.start];
      while (true) {
        final before = hands.editor.selection.start;
        hands.arrow(-1);
        if (hands.editor.selection.start == before) break;
        back.add(hands.editor.selection.start);
      }
      expect(back.length, places, reason: text);
    }
  });

  test('random edits lose no letter and break no table (20,000)', () {
    final random = Random(seed + 11);
    // Without the names that links to notes lead to, if they show something else.
    final names = RegExp(r'(?<!\\)\[\[[^\[\]|]*\\?\|(?=[^\[\]]*\]\])');
    String letters(String text) => (text
            .replaceAll(names, '[[')
            .replaceAll(RegExp('[^a-zA-Z]'), '')
            .split('')
          ..sort())
        .join();
    int hidden(String text) =>
        text.replaceAll(RegExp('[^a-zA-Z]'), '').length - letters(text).length;
    String shape(String text) => tables(text).map((t) => t.map((r) => r.length)).join(' ');
    for (var i = 0; i < 4000; i++) {
      final hands = Hands(
          TextEditingValue(text: note(random), selection: const TextSelection.collapsed(offset: 0)));
      for (var k = 0; k < 5; k++) {
        final text = hands.editor.text;
        final a = place(random, text), b = place(random, text);
        final range = random.nextInt(3) == 0;
        hands.editor.selection = range
            ? TextSelection(baseOffset: a, extentOffset: b)
            : TextSelection.collapsed(offset: a);
        final before = hands.editor.value;
        final s = before.selection;
        final all = NoteLines.of(text);
        final inTable = all.parsed[all.lineAt(s.start)].isTable &&
            all.cellAt(s.start) == all.cellAt(s.end) &&
            all.lineAt(s.start) == all.lineAt(s.end);
        final what = random.nextInt(6);
        switch (what) {
          case 0:
            hands.backspace();
          case 1:
            hands.delete();
          case 2:
            hands.type('|');
          case 3:
            hands.type('Q R\nS');
          case 4:
            hands.type(['x', ' ', '*', '\\', '`', '-'][random.nextInt(6)]);
          default:
            if (range) continue;
            hands.editor.moveCell(random.nextBool() ? 1 : -1);
        }
        final after = hands.editor.value;
        final reason = '$what in "${show(before)}" gave "${show(after)}"';
        final kept = letters(after.text);
        final gone = s.isCollapsed
            ? (what < 2 ? 1 : 0)
            : letters(text.substring(s.start, s.end)).length;
        final came = switch (what) { 3 => 3, 4 => 1, _ => 0 };
        // The address of a link goes with the last letter of its text.
        final was = letters(text).length;
        final spare = text.contains('](') && (what < 2 || !s.isCollapsed) ? 'httpkl'.length * 9 : 0;
        // The name of a link that became normal text can be read again.
        final shown = max(0, hidden(text) - hidden(after.text));
        expect(kept.length, inInclusiveRange(was - gone - spare, was + came + shown),
            reason: reason);
        if (inTable && what != 5 && !(what < 2 && s.isCollapsed)) {
          expect(shape(after.text), shape(text), reason: reason);
        }
        final now = NoteLines.of(after.text, draft: hands.editor.lines.draft);
        expect(now.settle(after.selection.extentOffset, typed: true), after.selection.extentOffset,
            reason: reason);
      }
    }
  });

  group('in the editor', () {
    Future<(MarkdownController, EditableTextState)> open(WidgetTester tester, String text,
        {double width = 800}) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = MarkdownController(text: text);
      addTearDown(controller.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: themeFor(Brightness.light),
        home: Scaffold(
          body: NoteEditor(
            controller: controller,
            autofocus: true,
            style: const TextStyle(fontSize: 16, height: 1.5),
          ),
        ),
      ));
      await tester.pump();
      return (controller, tester.state<EditableTextState>(find.byType(ParagraphEditableText)));
    }

    Offset caret(EditableTextState state, int offset) =>
        state.renderEditable.getLocalRectForCaret(TextPosition(offset: offset)).topLeft;

    testWidgets('columns line up, and the rule takes no room', (tester) async {
      const text = '| a | bb |\n|:--|--:|\n| a long one | c |\n\nx';
      final (_, state) = await open(tester, text);
      final a = caret(state, 2), long = caret(state, text.indexOf('a long'));
      expect(a.dx, closeTo(long.dx, 0.1));
      // Right-aligned ends meet.
      expect(caret(state, text.indexOf(' |\n|:')).dx,
          closeTo(caret(state, text.indexOf(' |\n\n')).dx, 1));
      final row = long.dy - a.dy;
      expect(row, inInclusiveRange(30, 45));
      expect(caret(state, text.length - 1).dy - long.dy, closeTo(row + 24, 8));
    });

    testWidgets('a tap goes into the cell, also into an empty one', (tester) async {
      const text = '| aaa | bbb |\n|---|---|\n|  |  |\n| ccc | ddd |';
      final (controller, state) = await open(tester, text);
      Future<void> tap(int offset, double dy) async {
        await tester.tapAt(state.renderEditable
            .localToGlobal(caret(state, offset) + Offset(2, dy)));
        await tester.pump(const Duration(milliseconds: 400));
      }

      for (final offset in [text.indexOf('bbb'), 26, text.indexOf('ddd'), 29]) {
        await tap(offset, 8);
        expect(controller.selection.start, offset);
      }
    });

    testWidgets('long text wraps in its cell, and the table fits', (tester) async {
      final text = '| ${'word ' * 60} | b |\n|---|---|\n| c | d |';
      final (controller, state) = await open(tester, text, width: 400);
      final b = text.indexOf('| b |') + 2;
      expect(caret(state, b).dx, lessThan(400 - 48));
      expect(caret(state, text.indexOf('| c')).dy, greaterThan(24 * 10));
      // Down goes through the wrapped lines, then to the next row.
      controller.selection = const TextSelection.collapsed(offset: 2);
      await tester.pump();
      var steps = 0;
      while (controller.selection.start < text.indexOf('| c') && steps < 50) {
        final before = controller.selection.start;
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(controller.selection.start, isNot(before));
        steps++;
      }
      expect(steps, inInclusiveRange(8, 40));
      // From the short cell beside it, one key is enough.
      controller.selection = TextSelection.collapsed(offset: b);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(controller.selection.start, greaterThan(text.indexOf('| c')));
    });

    testWidgets('Tab, Shift+Tab, Home and End', (tester) async {
      const text = '| aaa | bbb |\n|---|---|\n| ccc | ddd |';
      final (controller, _) = await open(tester, text);
      controller.selection = const TextSelection.collapsed(offset: 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      expect(controller.selection.start, text.indexOf('bbb') + 3);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      expect(controller.selection.start, text.indexOf('bbb'));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      expect(controller.selection.start, text.indexOf('bbb') + 3);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(controller.selection.start, 5);
      controller.selection = TextSelection.collapsed(offset: text.indexOf('ddd'));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      expect(controller.text, '$text\n|  |  |');
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('adding up letters says nearly the same as laying out each cell', (tester) async {
      addTearDown(() => ParagraphPainter.measuresExactly = false);
      final random = Random(4);
      const words = ['a', '**bold words**', '`code`', 'wonderful', '[a link](https://a.b)', 'iii',
        '~~no~~', 'WWWW', '', 'of', 'größer', '日本語の文', '🙂 smile'];
      var places = 0;
      for (var i = 0; i < 40; i++) {
        final columns = 1 + random.nextInt(5);
        String row() => '|${[
              for (var c = 0; c < columns; c++)
                ' ${[for (var w = random.nextInt(i.isEven ? 3 : 9); w > 0; w--) words[random.nextInt(words.length)]].join(' ')} ',
            ].join('|')}|';
        final text = '${row()}\n|${':-:|' * columns}\n${[for (var r = 0; r < 6; r++) row()].join('\n')}\n\nx';
        final seen = [
          for (final exactly in [true, false])
            await () async {
              ParagraphPainter.measuresExactly = exactly;
              await tester.pumpWidget(const SizedBox());
              final (_, state) = await open(tester, text);
              return [for (var at = 0; at < text.length; at += 3) caret(state, at)];
            }(),
        ];
        for (var k = 0; k < seen.first.length; k++) {
          places++;
          expect((seen.first[k] - seen.last[k]).distance, lessThanOrEqualTo(1.01),
              reason: '${seen.first[k]} ${seen.last[k]} table $i at ${k * 3}:\n$text');
        }
      }
      // ignore: avoid_print
      print('$places places of the cursor compared');
    });

    testWidgets('the right-click menu', (tester) async {
      const text = 'x\n\n| aaa | bbb |\n|---|---|\n| ccc | ddd |';
      final (controller, state) = await open(tester, text);
      Future<void> menu(int offset) async {
        await tester.tapAt(
            state.renderEditable.localToGlobal(caret(state, offset) + const Offset(2, 8)),
            buttons: kSecondaryButton,
            kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle(const Duration(milliseconds: 400));
      }

      await menu(text.indexOf('ccc'));
      for (final name in ['Add row', 'Add column', 'Remove row', 'Remove column', 'Remove table']) {
        expect(find.text(name), findsOneWidget);
      }
      expect(find.text('Add table'), findsNothing);
      await tester.tap(find.text('Add column'));
      await tester.pumpAndSettle();
      expect(tables(controller.text).single.last, ['ccc', '', 'ddd']);
      await menu(text.indexOf('aaa'));
      expect(find.text('Remove row'), findsNothing);
      await menu(0);
      await tester.tap(find.text('Add table'));
      await tester.pumpAndSettle();
      expect(tables(controller.text), hasLength(2));
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('above the keyboard of a phone', (tester) async {
      tester.view.physicalSize = const Size(360, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = MarkdownController(text: 'x')
        ..selection = const TextSelection.collapsed(offset: 1);
      addTearDown(controller.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: themeFor(Brightness.light),
        home: Scaffold(
          body: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
            FormatBar(controller: controller, onPicture: () {}),
          ]),
        ),
      ));
      await tester.tap(find.byTooltip('Add table'));
      await tester.pump();
      expect(tables(controller.text), hasLength(1));
      await tester.tap(find.byTooltip('Table'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add row'));
      await tester.pumpAndSettle();
      expect(tables(controller.text).single, hasLength(3));
      final before = controller.text;
      await tester.tap(find.byTooltip('Heading'));
      await tester.pump();
      expect(controller.text, before);
      expect(tester.takeException(), isNull);
    });

    testWidgets('undo brings a table back', (tester) async {
      const text = '| aaa | bbb |\n|---|---|\n| ccc | ddd |\n\nx';
      final (controller, state) = await open(tester, text);
      controller.selection = TextSelection(baseOffset: 2, extentOffset: text.length);
      await tester.pump(const Duration(seconds: 1));
      state.userUpdateTextEditingValue(
          TextEditingValue(
              text: text.substring(0, 2), selection: const TextSelection.collapsed(offset: 2)),
          SelectionChangedCause.keyboard);
      await tester.pump(const Duration(seconds: 1));
      expect(controller.text, isNot(text));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(seconds: 1));
      expect(controller.text, text);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });
}
