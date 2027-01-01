import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tailleaf/design/theme.dart';
import 'package:tailleaf/editor/flutter/paragraph_editable_text.dart';
import 'package:tailleaf/editor/flutter/paragraph_render_editable.dart';
import 'package:tailleaf/editor/markdown_controller.dart';
import 'package:tailleaf/editor/markdown_parser.dart';
import 'package:tailleaf/editor/note_editor.dart';
import 'package:tailleaf/editor/note_lines.dart';
import 'package:tailleaf/editor/picture_cache.dart';
import 'package:tailleaf/vault/picture_name.dart';

import 'note_lines_test.dart' show Hands, show;

PictureName name(int n, [int width = 400, int height = 300]) =>
    PictureName.make('$n'.padLeft(32, 'a'), width, height, 'png')!;

final big = name(3, 1000, 800);
final p = name(1).markdown;
final q = name(2).markdown;

/// A note with `P` and `Q` for pictures and `|` for the cursor.
TextEditingValue note(String marked) {
  final a = marked.indexOf('|'), b = marked.lastIndexOf('|');
  String full(String s) => s
      .replaceAllMapped(RegExp('P(?!ic)|Q|B'), (m) => {'P': p, 'Q': q, 'B': big.markdown}[m[0]]!);
  final start = full(marked.substring(0, a));
  if (a == b) {
    return TextEditingValue(
      text: start + full(marked.substring(a + 1)),
      selection: TextSelection.collapsed(offset: start.length),
    );
  }
  final middle = full(marked.substring(a + 1, b));
  return TextEditingValue(
    text: start + middle + full(marked.substring(b + 1)),
    selection:
        TextSelection(baseOffset: start.length, extentOffset: start.length + middle.length),
  );
}

String short(TextEditingValue value) => show(value).replaceAll(p, 'P').replaceAll(q, 'Q');

Future<Uint8List> png(int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawPaint(ui.Paint()..color = const Color(0xFFCC2200));
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  group('names', () {
    test('only our own', () {
      expect(name(1).path, 'Pictures/${'1'.padLeft(32, 'a')}-400x300.png');
      expect(PictureName.parse(name(1).path), name(1));
      final hash = 'a' * 32;
      for (final bad in [
        '',
        '../Pictures/$hash-1x1.png',
        'Pictures/../$hash-1x1.png',
        'Pictures/$hash-1x1.png/../../x',
        'Pictures/$hash-0x5.png',
        'Pictures/$hash-9000x5.png',
        'Pictures/$hash-99999x5.png',
        'Pictures/$hash-1x1.exe',
        'Pictures/$hash-1x1.png\n',
        'Pictures/${'A' * 32}-1x1.png',
        'Pictures/${'a' * 31}-1x1.png',
        r'Pictures\' '$hash-1x1.png',
        'pictures/$hash-1x1.png',
      ]) {
        expect(PictureName.parse(bad), isNull, reason: bad);
      }
    });

    test('found in a text', () {
      expect(PictureName.all('a $p b\n$q\n```\n$p'), {name(1).path, name(2).path});
      expect(PictureName.all('Pictures/ nothing'), isEmpty);
    });

    test('a line of its own', () {
      expect(parseLine(p).kind, LineKind.picture);
      expect(parseLine('  $p  ').picture, name(1));
      expect(parseLine('![](${name(1).path})').kind, LineKind.picture);
      expect(parseLine('text $p').kind, LineKind.text);
      expect(parseLine('- $p').kind, LineKind.bullet);
      expect(parseLine('![x](https://example.com/a.png)').kind, LineKind.text);
      expect(parseLine(p, '```').kind, LineKind.code);
    });
  });

  group('keys', () {
    void check(String from, void Function(Hands) keys, String to) =>
        test('$from becomes $to'.replaceAll('\n', '/'), () {
          final hands = Hands(note(from));
          keys(hands);
          expect(short(hands.editor.value), to);
        });

    check('a\nP|\nb', (h) => h.backspace(), 'a\n|\nb');
    check('a\n|P\nb', (h) => h.delete(), 'a\n|\nb');
    check('P|', (h) => h.backspace(), '|');
    check('a\n|P', (h) => h.backspace(), 'a|\nP');
    check('a\n\n|P', (h) => h.backspace(), 'a\n|P');
    check('a\nP\n|b', (h) => h.backspace(), 'a\nP|\nb');
    check('a\nP\n|\nb', (h) => h.backspace(), 'a\nP|\nb');
    check('a\nP|\nb', (h) => h.delete(), 'a\nP|\nb');
    check('a\nP|\n\nb', (h) => h.delete(), 'a\nP|\nb');
    check('a|\nP', (h) => h.delete(), 'a|\nP');
    check('P\n|Q', (h) => h.backspace(), 'P|\nQ');
    check('P|', (h) => h.type('x'), 'P\nx|');
    check('|P', (h) => h.type('x'), 'x|\nP');
    check('P|\nb', (h) => h.typeEach('xy'), 'P\nxy|\nb');
    check('|P\nb', (h) => h.typeEach('xy'), 'xy|\nP\nb');
    check('P|', (h) => h.type('\n'), 'P\n|');
    check('|P', (h) => h.type('\n'), '\n|P');
    check('a|b\n|P', (h) => h.backspace(), 'a|\nP');
    check('a|b\n|P', (h) => h.type('x'), 'ax|\nP');
    check('P|\na|b', (h) => h.backspace(), 'P|\nb');
    check('P|\na|b', (h) => h.type('x'), 'P\nx|b');
    check('P|\n- |b', (h) => h.backspace(), 'P|\nb');
    check('P|\n\n|Q', (h) => h.backspace(), 'P|\nQ');
    check('P|\n\n|Q', (h) => h.type('x'), 'P\nx|\nQ');
    check('a|b\nP|\nc', (h) => h.type(''), 'a|\nc');
    check('a|b\nP\nc|d', (h) => h.type('x'), 'ax|d');
    check('**a|b**\n|P', (h) => h.type(''), '**a**|\nP');
    check('|P\nQ|', (h) => h.type('x'), 'x|');
    check('a|\nP\nb', (h) => h.arrow(1), 'a\n|P\nb');
    check('a\n|P\nb', (h) => h.arrow(1), 'a\nP|\nb');
    check('a\nP|\nb', (h) => h.arrow(1), 'a\nP\n|b');
    check('a\nP\n|b', (h) => h.arrow(-1), 'a\nP|\nb');
    check('a\nP|\nb', (h) => h.arrow(-1), 'a\n|P\nb');
    check('a\n|P\nb', (h) => h.arrow(-1), 'a|\nP\nb');
    check('P|', (h) => h.editor.toggleMark(Mark.bold), 'P|');
    check('P|', (h) => h.editor.toggleLines(LineKind.bullet), 'P|');
  });

  group('adding', () {
    void check(String from, String to, {int count = 1}) =>
        test('$from becomes $to'.replaceAll('\n', '/'), () {
          final hands = Hands(note(from));
          hands.editor.addPictures([p, q].take(count).toList());
          expect(short(hands.editor.value), to);
        });

    check('|', 'P\n|');
    check('ab|', 'ab\nP\n|');
    check('a|b\nc', 'ab\nP\n|c');
    check('a\n|\nc', 'a\nP\n|c');
    check('a\n|b', 'a\nP\n|b');
    check('- a|b\n- c', '- ab\nP\n- |c');
    check('Q|\nc', 'Q\nP\n|c');
    check('a|b', 'ab\nP\nQ\n|', count: 2);
    check('```\na|b\n```\nc', '```\nab\n```\nP\n|c');
    check('```\na|b', '```\nab\n```\nP\n|');
    check('x|ab|y', 'xaby\nP\n|');
  });

  group('on the screen', () {
    late MarkdownController controller;
    late PictureCache cache;
    late Map<String, Uint8List?> files;
    final asked = <String>[];

    Future<ParagraphRenderEditable> open(WidgetTester tester, String marked) async {
      cache = PictureCache((name) async {
        asked.add(name.path);
        return files[name.path];
      });
      controller = MarkdownController(pictures: cache)..value = note(marked);
      addTearDown(controller.dispose);
      addTearDown(cache.dispose);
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
      await tester.pump(const Duration(seconds: 1));
      final state = tester.state<ParagraphEditableTextState>(find.byType(ParagraphEditableText));
      return state.renderEditable as ParagraphRenderEditable;
    }

    Future<void> loaded(WidgetTester tester) async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
    }

    setUp(() {
      files = {};
      asked.clear();
    });

    Rect caret(ParagraphRenderEditable render, int offset) =>
        render.getLocalRectForCaret(TextPosition(offset: offset));

    testWidgets('it has its room before it is loaded, and is loaded at the shown size',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(500, 900);
      addTearDown(tester.view.reset);
      final render = await open(tester, 'a|\nB\nend');
      final end = controller.text.length;
      // 500 less the padding: 452 wide, so about 361 high.
      final before = caret(render, end).top;
      expect(before, inInclusiveRange(24 + 355, 24 + 395));
      expect(asked, [big.path]);
      expect(cache.bytes, 0);

      files[big.path] = await tester.runAsync(() => png(1000, 800));
      cache.retry();
      await loaded(tester);
      expect(caret(render, end).top, before);
      final (state, image) = cache.get(big, const Size(400, 300));
      expect(state, PictureState.ready);
      expect(image!.width, inInclusiveRange(440, 452));
    });

    testWidgets('the cursor, a selection and taps know where it is', (tester) async {
      final render = await open(tester, 'above|\nP\nbelow');
      final start = 'above\n'.length, end = start + p.length;
      final first = caret(render, start), last = caret(render, end);
      expect(first.left, lessThan(2));
      expect(last.left, inInclusiveRange(398, 404));
      expect(last.bottom - first.top, closeTo(300, 2));
      expect(first.height, lessThan(30));

      final boxes = render.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: end));
      expect(boxes.any((b) => b.toRect().size == const Size(400, 300)), isTrue);
      expect(
        render.getBoxesForSelection(TextSelection(baseOffset: end, extentOffset: end + 1)),
        isEmpty,
      );

      int at(double x, double y) =>
          render.getPositionForPoint(render.localToGlobal(Offset(x, y))).offset;
      expect(at(20, first.top + 100), start);
      expect(at(390, first.top + 100), end);
      expect(at(600, first.top + 100), end);

      controller.selection = const TextSelection.collapsed(offset: 2);
      final reached = <int>[];
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        reached.add(controller.lines.lineAt(controller.selection.extentOffset));
      }
      expect(reached, [1, 2, 2]);
      for (var i = 0; i < 2; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
      }
      expect(controller.lines.lineAt(controller.selection.extentOffset), 0);
    });

    testWidgets('one that is missing or damaged says so', (tester) async {
      files[name(1).path] = Uint8List.fromList([1, 2, 3]);
      await open(tester, '|P\nQ');
      await loaded(tester);
      const size = Size(400, 300);
      expect(cache.get(name(1), size).$1, PictureState.damaged);
      expect(cache.get(name(2), size).$1, PictureState.missing);
      expect(tester.takeException(), isNull);
      // A damaged one is not read again and again.
      asked.clear();
      await tester.pump();
      expect(asked, isEmpty);
    });

    testWidgets('undo brings it back', (tester) async {
      await open(tester, 'a\nP|\nb');
      final text = controller.text;
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump(const Duration(seconds: 1));
      expect(controller.text, 'a\n\nb');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(seconds: 1));
      expect(controller.text, text);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  });

  // More rounds: `flutter test --dart-define=SEED=1000`.
  test('random edits never break a picture or lose a letter (20,000)', () {
    final random = Random(const int.fromEnvironment('SEED') + 4);
    const others = ['', 'ab', '- c', '# d e', '**f**', '---', '- [ ] g', '> h'];
    String letters(String text) =>
        (text.replaceAll(RegExp(r'!\[Picture\]\([^)]*\)|[^a-zA-Z]'), '').split('')..sort()).join();
    int count(String text) => NoteLines.of(text).parsed.where((l) => l.picture != null).length;
    var gone = 0;
    for (var i = 0; i < 4000; i++) {
      final hands = Hands(TextEditingValue(
        text: [
          for (var n = 1 + random.nextInt(5); n > 0; n--)
            random.nextInt(3) == 0
                ? name(random.nextInt(9)).markdown
                : others[random.nextInt(others.length)],
        ].join('\n'),
        selection: const TextSelection.collapsed(offset: 0),
      ));
      for (var k = 0; k < 5; k++) {
        final text = hands.editor.text;
        final a = random.nextInt(text.length + 1), b = random.nextInt(text.length + 1);
        hands.editor.selection = random.nextInt(4) == 0
            ? TextSelection(baseOffset: a, extentOffset: b)
            : TextSelection.collapsed(offset: a);
        final before = hands.editor.value;
        final what = random.nextInt(5);
        switch (what) {
          case 0:
            hands.backspace();
          case 1:
            hands.delete();
          case 2:
            hands.type('\n');
          case 3:
            hands.type('q');
          default:
            hands.editor.addPictures([name(random.nextInt(9)).markdown]);
        }
        final after = hands.editor.value;
        final reason = '$what in "${show(before)}" gave "${show(after)}"';
        final had = count(before.text) + (what == 4 ? 1 : 0), has = count(after.text);
        // Nothing is left of a picture that went, and one that stays is a line of its own.
        expect('Pictures/'.allMatches(after.text).length, has, reason: reason);
        if (!before.selection.isCollapsed) continue;
        expect(has, inInclusiveRange(had - (what < 2 ? 1 : 0), had), reason: reason);
        if (has < had) gone++;
        // A rule also goes in one step, and has no letters.
        final was = letters(before.text).length, now = letters(after.text).length;
        expect(now, inInclusiveRange(was - (what < 2 ? 1 : 0), was + (what == 3 ? 1 : 0)),
            reason: reason);
      }
    }
    expect(gone, greaterThan(500));
  });

  test('memory stays within the limit', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final bytes = await png(100, 100);
    final cache = PictureCache((_) async => bytes, limit: 200000);
    addTearDown(cache.dispose);
    for (var i = 0; i < 20; i++) {
      final done = Completer<void>();
      void heard() => done.isCompleted ? null : done.complete();
      cache
        ..addListener(heard)
        ..beginFrame()
        ..get(name(i, 100, 100), const Size(100, 100));
      await done.future;
      cache.removeListener(heard);
      expect(cache.bytes, lessThanOrEqualTo(200000));
    }
    expect(cache.bytes, greaterThan(100000));
  });
}
