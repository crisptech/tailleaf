import 'dart:math';
import 'dart:ui' show CheckedState, PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tailleaf/design/theme.dart';
import 'package:tailleaf/editor/format_bar.dart';
import 'package:tailleaf/editor/markdown_controller.dart';
import 'package:tailleaf/editor/markdown_parser.dart';
import 'package:tailleaf/editor/note_editor.dart';
import 'package:tailleaf/editor/note_lines.dart';

const seed = int.fromEnvironment('SEED', defaultValue: 7);

String seen(MarkdownController c) =>
    [for (var i = 0; i < c.lines.parsed.length; i++) c.lines.visible(i)].join('\n');

/// Types [added] over the last [erased] characters, as a keyboard would.
void type(MarkdownController c, String added, {int erased = 0}) {
  final at = c.selection.extentOffset;
  final before = c.value;
  final after = TextEditingValue(
    text: before.text.replaceRange(at - erased, at, added),
    selection: TextSelection.collapsed(offset: at - erased + added.length),
  );
  c.value = c.edited(before, after);
}

MarkdownController at(String text, [int? offset]) => MarkdownController(text: text)
  ..selection = TextSelection.collapsed(offset: offset ?? text.length);

void main() {
  group('bold switched on before typing', () {
    test('gives bold words, and ends when switched off', () {
      final c = at('Buy ');
      c.toggleMark(Mark.bold);
      expect(c.marks(Mark.bold), isTrue);
      for (final key in 'two big'.split('')) {
        type(c, key);
      }
      expect(c.text, 'Buy **two big**');
      c.toggleMark(Mark.bold);
      expect(c.marks(Mark.bold), isFalse);
      type(c, ' bags');
      expect(c.text, 'Buy **two big** bags');
    });

    test('survives Backspace and corrected words', () {
      final c = at('')..toggleMark(Mark.bold);
      type(c, 'h');
      type(c, 'e');
      type(c, 'k');
      type(c, '', erased: 1);
      type(c, 'l');
      expect(c.text, '**hel**');
      type(c, 'hello ', erased: 3);
      expect(c.text, '**hello** ');
      type(c, '', erased: 1);
      type(c, '!');
      expect(c.text, '**hello!**');
    });

    test('moving the cursor or a new line ends it', () {
      final c = at('one')..toggleMark(Mark.bold);
      expect(c.text, '**one**', reason: 'a word at the cursor is made bold');
      final d = at('one ')..toggleMark(Mark.bold);
      d.selection = const TextSelection.collapsed(offset: 1);
      expect(d.marks(Mark.bold), isFalse);
      final e = at('')..toggleMark(Mark.bold);
      type(e, 'a');
      type(e, '\n');
      type(e, 'b');
      expect(e.text, '**a**\nb');
    });

    test('what is seen is what was typed (3,000 random runs)', () {
      final random = Random(seed);
      const keys = ['a', 'b', 'é', ' ', ' ', '.', ',', '-', '(', '*', '_', '`', '1'];
      var bold = 0;
      for (var run = 0; run < 3000; run++) {
        final c = at(['', 'x ', '# T ', '- [ ] ', '> q ', '**a** ', '1. '][random.nextInt(7)]);
        // At the start of a line, a typed `- ` is a list, so only letters there.
        final bare = random.nextBool();
        if (!bare) type(c, 'w ');
        final start = seen(c);
        c.toggleMark(random.nextBool() ? Mark.bold : Mark.italic);
        if (random.nextInt(4) == 0) c.toggleMark(Mark.bold);
        var typed = '';
        final plain = bare || random.nextBool();
        for (var i = 0; i < 12; i++) {
          // Erasing a typed mark erases the letter before it once it is hidden.
          if (plain && typed.isNotEmpty && random.nextInt(5) == 0) {
            typed = typed.substring(0, typed.length - 1);
            type(c, '', erased: 1);
          } else {
            final key = keys[random.nextInt(bare ? 5 : plain ? 8 : keys.length)];
            // In Markdown, spaces right after `1.` belong to the number.
            if (key == ' ' && typed.trim().isEmpty) continue;
            typed += key;
            type(c, key);
          }
          // Typed marks may become formatting, so then only letters are compared.
          String same(String s) => plain ? s : s.replaceAll(RegExp('[*_`]'), '');
          expect(same(seen(c)), same(start + typed), reason: '${c.text} after "$typed"');
        }
        if (c.text.contains('*')) bold++;
      }
      expect(bold, greaterThan(1500));
    });
  });

  group('line buttons', () {
    test('a heading gets smaller, then plain', () {
      final c = at('Plan');
      final got = [
        for (var i = 0; i < 4; i++) (c..toggleLines(LineKind.heading)).text,
      ];
      expect(got, ['# Plan', '## Plan', '### Plan', 'Plan']);
      expect(c.selection.extentOffset, 4);
    });

    test('lists and tasks, on many lines, keep depth', () {
      final c = at('milk\n\n  - rye\n1. tea');
      c.selection = TextSelection(baseOffset: 0, extentOffset: c.text.length);
      c.toggleLines(LineKind.task);
      expect(c.text, '- [ ] milk\n\n  - [ ] rye\n- [ ] tea');
      c.toggleLines(LineKind.bullet);
      expect(c.text, '- milk\n\n  - rye\n- tea');
      c.toggleLines(LineKind.bullet);
      expect(c.text, 'milk\n\nrye\ntea');
    });

    test('on an empty line, typing goes on in the item', () {
      final c = at('')..toggleLines(LineKind.task);
      type(c, 'milk');
      expect(c.text, '- [ ] milk');
    });

    test('never turn the rest of the note into code', () {
      const text = '- ```\nafter';
      final c = at(text, 3)..toggleLines(LineKind.bullet);
      expect(c.text, text);
    });

    test('never lose a word (5,000 random presses)', () {
      final random = Random(seed + 1);
      const lines = ['', 'word', '# head', '  - deep', '- [x] done', '> said', '3. three',
          '```', 'code', '---', '**b** c'];
      List<String> words(String s) =>
          RegExp('[a-z]{2,}').allMatches(s).map((m) => m[0]!).toList();
      for (var run = 0; run < 5000; run++) {
        final text = [for (var i = 0; i < 6; i++) lines[random.nextInt(lines.length)]].join('\n');
        final c = MarkdownController(text: text)
          ..selection = TextSelection(
              baseOffset: random.nextInt(text.length + 1),
              extentOffset: random.nextInt(text.length + 1));
        c.toggleLines([LineKind.heading, LineKind.bullet, LineKind.task][random.nextInt(3)]);
        expect(words(c.text), words(text), reason: '$text\n=>\n${c.text}');
      }
    });
  });

  test('finds links and where they lead', () {
    const text = 'see [the shop](https://a.example/x "Shop") or https://b.example.\n[c](<d>)';
    final lines = NoteLines.of(text);
    expect(lines.linkAt(1), isNull);
    expect(lines.linkAt(text.indexOf('shop'))!.address, 'https://a.example/x');
    expect(lines.linkAt(text.indexOf('b.ex'))!.address, 'https://b.example');
    expect(lines.linkAt(text.indexOf('c]'))!.address, 'd');
  });

  Future<(MarkdownController, List<String>)> show(WidgetTester tester, String text) async {
    final controller = MarkdownController(text: text);
    addTearDown(controller.dispose);
    final opened = <String>[];
    await tester.pumpWidget(MaterialApp(
      theme: themeFor(Brightness.light),
      home: Scaffold(
        body: Column(
          children: [
            Expanded(
              child: NoteEditor(
                controller: controller,
                style: Type.editor,
                autofocus: true,
                onOpenLink: (link) => opened.add(link.address),
              ),
            ),
            FormatBar(controller: controller),
          ],
        ),
      ),
    ));
    await tester.pump();
    return (controller, opened);
  }

  final phone = TargetPlatformVariant.only(TargetPlatform.android);
  final computer = TargetPlatformVariant.only(TargetPlatform.windows);

  // The box is 27 wide and 26 high. Padding is 24, so its middle is at (37, 37).
  testWidgets('a finger next to a tick box still ticks it', (tester) async {
    final (controller, _) = await show(tester, '- [ ] milk\n\ntext');
    for (final (spot, ticks) in [
      (const Offset(37, 37), true),
      (const Offset(5, 37), true),
      (const Offset(37, 57), true),
      (const Offset(37, 70), false),
      (const Offset(80, 37), false),
    ]) {
      final before = controller.text;
      await tester.tapAt(spot);
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.text != before, ticks, reason: '$spot');
    }
  }, variant: phone);

  testWidgets('of two boxes, the one under the finger is ticked', (tester) async {
    final (controller, _) = await show(tester, '- [ ] one\n- [ ] two');
    await tester.tapAt(const Offset(37, 48));
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.text, '- [x] one\n- [ ] two');
    await tester.tapAt(const Offset(37, 53));
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.text, '- [x] one\n- [x] two');
  }, variant: phone);

  testWidgets('three boxes ticked quickly are all ticked', (tester) async {
    final (controller, _) = await show(tester, '- [ ] one\n- [ ] two\n- [ ] three');
    for (final y in [37.0, 62.0, 88.0]) {
      await tester.tapAt(Offset(37, y));
      await tester.pump(const Duration(milliseconds: 80));
    }
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.text, '- [x] one\n- [x] two\n- [x] three');
  }, variant: phone);

  testWidgets('a finger opens a link, but not beside it or in the Markdown view', (tester) async {
    final (controller, opened) = await show(tester, '[shop](https://a.example) and more');
    await tester.tapAt(const Offset(40, 37));
    await tester.pump(const Duration(milliseconds: 500));
    expect(opened, ['https://a.example']);
    await tester.tapAt(const Offset(500, 37));
    await tester.pump(const Duration(milliseconds: 500));
    controller.showMarks = true;
    await tester.pump();
    await tester.tapAt(const Offset(40, 37));
    await tester.pump(const Duration(milliseconds: 500));
    expect(opened, hasLength(1));
  }, variant: phone);

  testWidgets('a mouse needs Ctrl to open a link', (tester) async {
    final (_, opened) = await show(tester, '[shop](https://a.example) and more');
    await tester.tapAt(const Offset(40, 37), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 500));
    expect(opened, isEmpty);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tapAt(const Offset(40, 37), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(opened, ['https://a.example']);
  }, variant: computer);

  testWidgets('a screen reader finds boxes, headings and links', (tester) async {
    final semantics = tester.ensureSemantics();
    final (controller, opened) =
        await show(tester, '# Plan\n- [ ] milk\n- [x] tea\n[shop](https://a.example)');
    await tester.pump();
    final milk = find.semantics.byLabel('milk');
    expect(milk, findsOne);
    expect(milk.evaluate().single.getSemanticsData().flagsCollection.isChecked,
        CheckedState.isFalse);
    expect(find.semantics.byLabel('tea').evaluate().single.getSemanticsData()
        .flagsCollection.isChecked, CheckedState.isTrue);
    expect(find.semantics.byLabel('Plan').evaluate().single.getSemanticsData()
        .flagsCollection.isHeader, isTrue);
    tester.semantics.tap(milk);
    tester.semantics.tap(find.semantics.byLabel('shop'));
    await tester.pump();
    expect(controller.text, contains('- [x] milk'));
    expect(opened, ['https://a.example']);
    semantics.dispose();
  }, variant: phone);

  testWidgets('the bar formats and keeps the keyboard', (tester) async {
    final (controller, _) = await show(tester, 'one two');
    controller.selection = const TextSelection.collapsed(offset: 1);
    await tester.tap(find.byTooltip('Bold'));
    await tester.pump();
    await tester.tap(find.byTooltip('Tick box'));
    await tester.pump();
    expect(controller.text, '- [ ] **one** two');
    expect(tester.testTextInput.isVisible, isTrue);
    final size = tester.getSize(find.widgetWithIcon(IconButton, Icons.format_bold));
    expect(size.shortestSide, greaterThanOrEqualTo(48));
  }, variant: phone);
}
