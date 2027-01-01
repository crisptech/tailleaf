import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tailleaf/editor/markdown_controller.dart';
import 'package:tailleaf/editor/paragraph_painter.dart';

import '../../bench/note_generator.dart';

const _styles = MarkdownStyles(
  marker: Color(0xFF888888),
  accent: Color(0xFF006644),
  onAccent: Color(0xFFFFFFFF),
  line: Color(0xFFCCCCCC),
  quote: Color(0xFF555555),
  codeBackground: Color(0xFFEEEEEE),
);
const _caret = Rect.fromLTWH(0, 0, 2, 20);

/// Compares every answer the editor asks for with Flutter's own painter.
void _expectSame(ParagraphPainter ours, TextPainter flutter, {int step = 1}) {
  final text = flutter.plainText;
  expect(ours.plainText, text);
  expect(ours.width, closeTo(flutter.width, 0.01));
  expect(ours.height, closeTo(flutter.height, 0.01));
  expect(ours.preferredLineHeight, flutter.preferredLineHeight);

  void near(Offset a, Offset b, String what) =>
      expect((a - b).distance, lessThan(0.01), reason: '$what: $a, not $b');

  for (var i = 0; i <= text.length; i += step) {
    for (final affinity in TextAffinity.values) {
      final position = TextPosition(offset: i, affinity: affinity);
      final where = 'offset $i $affinity in ${text.length} characters, '
          'near "${text.substring(max(0, i - 12), i)}|${text.substring(i, min(text.length, i + 12))}"';
      near(ours.getOffsetForCaret(position, _caret),
          flutter.getOffsetForCaret(position, _caret), 'caret, $where');
      expect(ours.getFullHeightForCaret(position, _caret),
          closeTo(flutter.getFullHeightForCaret(position, _caret), 0.01),
          reason: 'caret height, $where');
      // Looking back from the start of the note, Flutter answers with the end
      // of the note. Ours answers with the first word.
      if (i > 0 || affinity == TextAffinity.downstream) {
        expect(ours.getWordBoundary(position), flutter.getWordBoundary(position),
            reason: 'word, $where');
      }
      // Flutter's answer is wrong for the last two lines of a note that ends in
      // a line break, and undefined for an empty note. See the test below.
      final tail = text.length < 2
          ? 0
          : text.endsWith('\n')
              ? text.lastIndexOf('\n', max(0, text.length - 2)) + 1
              : text.length + 1;
      if (i < tail) {
        expect(ours.getLineBoundary(position), flutter.getLineBoundary(position),
            reason: 'line, $where');
      }
    }
    expect(ours.getOffsetAfter(i), flutter.getOffsetAfter(i));
    expect(ours.getOffsetBefore(i), flutter.getOffsetBefore(i));
    final a = ours.wordBoundaries.moveByWordBoundary;
    final b = flutter.wordBoundaries.moveByWordBoundary;
    expect(a.getLeadingTextBoundaryAt(i), b.getLeadingTextBoundaryAt(i),
        reason: 'previous word from $i');
    expect(a.getTrailingTextBoundaryAt(i), b.getTrailingTextBoundaryAt(i),
        reason: 'next word from $i');
  }

  for (var y = -5.0; y < flutter.height + 10; y += 7 * step) {
    for (final x in [-5.0, 3.0, 60.0, 151.0, 290.0, 400.0]) {
      final at = Offset(x, y);
      expect(ours.getPositionForOffset(at), flutter.getPositionForOffset(at),
          reason: 'tap at $at');
    }
  }

  final a = ours.computeLineMetrics();
  final b = flutter.computeLineMetrics();
  expect(a.length, b.length);
  for (var i = 0; i < a.length; i++) {
    expect(a[i].baseline, closeTo(b[i].baseline, 0.01), reason: 'line $i');
    expect(a[i].left, closeTo(b[i].left, 0.01), reason: 'line $i');
    expect(a[i].lineNumber, b[i].lineNumber);
  }
}

void _expectSameSelection(
  ParagraphPainter ours,
  TextPainter flutter,
  TextSelection selection,
) {
  for (final height in [ui.BoxHeightStyle.tight, ui.BoxHeightStyle.max]) {
    // Zero-width boxes draw nothing.
    List<TextBox> boxes(TextPainter p) => [
          for (final box in p.getBoxesForSelection(selection, boxHeightStyle: height))
            if (box.right - box.left > 0.01) box,
        ];
    final a = boxes(ours);
    final b = boxes(flutter);
    expect(a.length, b.length, reason: '$selection $height\n$a\n$b');
    for (var i = 0; i < a.length; i++) {
      for (final (x, y) in [
        (a[i].left, b[i].left),
        (a[i].top, b[i].top),
        (a[i].right, b[i].right),
        (a[i].bottom, b[i].bottom),
      ]) {
        expect(x, closeTo(y, 0.01), reason: '$selection $height box $i');
      }
    }
  }
}

void main() {
  test('Home and End stay on their line when the note ends in a break', () {
    TextSpan line(String text) => TextSpan(children: [
          if (text.length > 1) TextSpan(text: text.substring(0, text.length - 1)),
          const TextSpan(text: '\n'),
        ]);
    final p = ParagraphPainter(
      text: TextSpan(children: [line('ab\n'), line('\n'), const TextSpan(text: '')]),
      textDirection: TextDirection.ltr,
    )..layout(minWidth: 300, maxWidth: 300);
    TextRange at(int i) => p.getLineBoundary(TextPosition(offset: i));
    expect(at(0), const TextRange(start: 0, end: 2));
    expect(at(2), const TextRange(start: 0, end: 2));
    expect(at(3), const TextRange.collapsed(3));
    expect(at(4), const TextRange.collapsed(4));
    p.dispose();
  });

  late BuildContext context;

  Future<void> start(WidgetTester tester) => tester.pumpWidget(MaterialApp(
        theme: ThemeData(extensions: const [_styles]),
        home: Builder(builder: (c) {
          context = c;
          return const SizedBox();
        }),
      ));

  TextSpan span(MarkdownController controller) => controller.buildTextSpan(
        context: context,
        style: const TextStyle(fontSize: 16, height: 1.5),
        withComposing: false,
      );

  (ParagraphPainter, TextPainter) painters() {
    final ours = ParagraphPainter(textDirection: TextDirection.ltr);
    final flutter = TextPainter(textDirection: TextDirection.ltr);
    addTearDown(ours.dispose);
    addTearDown(flutter.dispose);
    return (ours, flutter);
  }

  testWidgets('matches Flutter on hand-picked notes', (tester) async {
    await start(tester);
    final (ours, flutter) = painters();
    for (final text in [
      '',
      'one line',
      '\n',
      '\n\n\n',
      'ends with a break\n',
      '# Title\n\nSome **bold** words that are long enough to wrap twice.\n- a\n- b',
      'emoji 😀 and é\n👨‍👩‍👧 family\n\n> quote',
      '```\ncode  here\n\n```\nafter',
      '   leading and trailing   \n\ttab',
      'עברית and English\nمرحبا',
    ]) {
      final controller = MarkdownController(text: text, showMarks: true);
      for (final width in [300.0, 120.0]) {
        for (final p in [ours, flutter]) {
          p
            ..text = span(controller)
            ..layout(minWidth: width, maxWidth: width);
        }
        _expectSame(ours, flutter);
        for (var a = 0; a <= text.length; a++) {
          for (var b = a; b <= text.length; b += 3) {
            _expectSameSelection(ours, flutter,
                TextSelection(baseOffset: a, extentOffset: b));
          }
        }
      }
      controller.dispose();
    }
  });

  testWidgets('still matches after 300 random edits', (tester) async {
    await start(tester);
    final (ours, flutter) = painters();
    final random = Random(11);
    final controller = MarkdownController(text: generateNote(bytes: 1500), showMarks: true);
    addTearDown(controller.dispose);
    const pieces = ['x', ' ', '\n', '\n\n', '**', '```\n', '# ', '😀', 'some words'];
    for (var i = 0; i < 300; i++) {
      final text = controller.text;
      // Never cut an emoji in half: that is not valid text.
      int whole(int i) =>
          i < text.length && TextPainter.isLowSurrogate(text.codeUnitAt(i)) ? i + 1 : i;
      final at = whole(random.nextInt(text.length + 1));
      final to = whole(min(text.length, at + random.nextInt(12)));
      controller.text = random.nextInt(3) == 0
          ? text.replaceRange(at, to, '')
          : text.replaceRange(at, at, pieces[random.nextInt(pieces.length)]);
      // Changing the width now and then must refresh every line.
      final width = i % 50 < 25 ? 300.0 : 220.0;
      for (final p in [ours, flutter]) {
        p
          ..text = span(controller)
          ..layout(minWidth: width, maxWidth: width);
      }
      _expectSame(ours, flutter, step: 97);
      final a = random.nextInt(controller.text.length + 1);
      final b = random.nextInt(controller.text.length + 1);
      _expectSameSelection(
          ours, flutter, TextSelection(baseOffset: min(a, b), extentOffset: max(a, b)));
    }
  });

  testWidgets('tables that were edited stand where new ones would (1,500 edits)', (tester) async {
    await start(tester);
    final random = Random(12);
    final kept = ParagraphPainter(textDirection: TextDirection.ltr);
    addTearDown(kept.dispose);
    var controller = MarkdownController();
    const pieces = ['x', 'wonderful ', ' ', '|', '\n', '**', '| a | b |\n', '\n\n', 'i'];
    for (var i = 0; i < 1500; i++) {
      if (i % 150 == 0) {
        String row(int most) =>
            '|${[for (var c = 0; c < 3; c++) ' ${'word ' * random.nextInt(most)}'].join('|')}|\n';
        controller.dispose();
        controller = MarkdownController(
            text: '${row(3)}|---|:-:|--:|\n${[for (var r = 0; r < 8; r++) row(r == 3 ? 14 : 4)].join()}\nend');
      }
      final text = controller.text;
      // Mostly letters in one place, as somebody types.
      final at = i % 30 < 20 ? min(text.length, 3 + i % 30) : random.nextInt(text.length + 1);
      controller.text = i % 30 < 20
          ? text.replaceRange(at, at, 'w')
          : random.nextInt(3) == 0
              ? text.replaceRange(at, min(text.length, at + random.nextInt(9)), '')
              : text.replaceRange(at, at, pieces[random.nextInt(pieces.length)]);
      final width = i % 100 < 80 ? 400.0 : 260.0;
      final fresh = ParagraphPainter(textDirection: TextDirection.ltr);
      for (final p in [kept, fresh]) {
        p
          ..text = span(controller)
          ..layout(minWidth: width, maxWidth: width);
      }
      expect(kept.height, fresh.height, reason: 'edit $i');
      for (var k = 0; k <= controller.text.length; k += 2) {
        final position = TextPosition(offset: k);
        expect(kept.getOffsetForCaret(position, _caret), fresh.getOffsetForCaret(position, _caret),
            reason: 'edit $i, offset $k in\n${controller.text}');
      }
      fresh.dispose();
    }
    controller.dispose();
  });

  testWidgets('one key in a 100 KB note lays out one line', (tester) async {
    await start(tester);
    final (ours, _) = painters();
    final controller = MarkdownController(text: generateNote(bytes: 100 * 1024), showMarks: true);
    addTearDown(controller.dispose);
    ours
      ..text = span(controller)
      ..layout(minWidth: 600, maxWidth: 600);
    expect(ours.takeLayoutCount(), greaterThan(500));
    for (var i = 0; i < 20; i++) {
      controller.text = controller.text.replaceRange(50000, 50000, 'x');
      ours
        ..text = span(controller)
        ..layout(minWidth: 600, maxWidth: 600);
      expect(ours.takeLayoutCount(), 1);
    }
  });
}
