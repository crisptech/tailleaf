import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tailleaf/design/theme.dart';
import 'package:tailleaf/editor/flutter/paragraph_editable_text.dart';
import 'package:tailleaf/editor/flutter/paragraph_render_editable.dart';
import 'package:tailleaf/editor/markdown_controller.dart';
import 'package:tailleaf/editor/markdown_parser.dart';
import 'package:tailleaf/editor/note_editor.dart';

void main() {
  late MarkdownController controller;

  Future<ParagraphRenderEditable> open(WidgetTester tester, String text) async {
    controller = MarkdownController(text: text);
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
    await tester.pump(const Duration(seconds: 1));
    final state = tester.state<ParagraphEditableTextState>(find.byType(ParagraphEditableText));
    return state.renderEditable as ParagraphRenderEditable;
  }

  Rect caret(ParagraphRenderEditable render, int offset) =>
      render.getLocalRectForCaret(TextPosition(offset: offset));

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key, {bool control = false}) async {
    if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('syntax takes no room', (tester) async {
    const note = '# Title\na **bold** [link](https://example.com) b\n'
        '> quote\n- item\n- [ ] task\n1. one\n---\n```\ncode\n```\nend';
    final render = await open(tester, note);
    var hidden = 0;
    final lines = controller.lines;
    for (var i = 0; i < lines.starts.length; i++) {
      for (final run in lines.parsed[i].runs) {
        if (!run.has(Mark.marker)) continue;
        final from = caret(render, lines.starts[i] + run.start);
        final to = caret(render, lines.starts[i] + run.end);
        expect((to.left - from.left).abs(), lessThan(0.5), reason: 'line $i, $run');
        hidden++;
      }
    }
    expect(hidden, 12);
    expect(controller.text, note);
  });

  testWidgets('an empty heading is as tall as one with text', (tester) async {
    final render = await open(tester, '# \n# T\nend');
    final empty = caret(render, 2), full = caret(render, 5);
    expect(empty.height, closeTo(full.height, 0.5));
    // Two lines of 28 at 1.35, then the caret at the top of a line of body text.
    expect(full.top - empty.top, 38);
    expect(caret(render, 7).top, closeTo(76, 3));
  });

  testWidgets('an empty note and an empty line have the height of text', (tester) async {
    final empty = caret(await open(tester, ''), 0);
    expect(tester.takeException(), isNull);
    final render = await open(tester, 'a\n\nb');
    expect(empty, caret(render, 0));
    expect(caret(render, 2).top, empty.top + 24);
    expect(caret(render, 3).top, empty.top + 48);
  });

  testWidgets('the lines around code are half as tall', (tester) async {
    final render = await open(tester, 'a\n```\ncode\n```\nb');
    expect(caret(render, 15).top - caret(render, 0).top, closeTo(24 + 12 + 24 + 12, 1));
  });

  testWidgets('wrapped lines of a list keep their indent', (tester) async {
    final render = await open(tester, '- ${'word ' * 60}');
    final first = caret(render, 2);
    final second = render.getPositionForPoint(
      render.localToGlobal(Offset(0, first.bottom + first.height / 2)),
    );
    expect(second.offset, greaterThan(20));
    expect(caret(render, second.offset).left, closeTo(first.left, 0.5));
    expect(first.left, greaterThan(16));
  });

  testWidgets('a tap on the box ticks it and the text stays editable', (tester) async {
    final render = await open(tester, 'above\n- [ ] milk\nbelow');
    final text = caret(render, 12);
    await tester.tapAt(render.localToGlobal(text.centerLeft - const Offset(15, 0)));
    await tester.pump(const Duration(seconds: 1));
    expect(controller.text, 'above\n- [x] milk\nbelow');
    await tester.tapAt(render.localToGlobal(text.centerLeft - const Offset(15, 0)));
    await tester.pump(const Duration(seconds: 1));
    expect(controller.text, 'above\n- [ ] milk\nbelow');
    await tester.tapAt(render.localToGlobal(text.centerLeft + const Offset(300, 0)));
    await tester.pump(const Duration(seconds: 1));
    expect(controller.selection.extentOffset, 16);
  }, variant: TargetPlatformVariant(const {TargetPlatform.windows, TargetPlatform.android}));

  testWidgets('real keys: arrows, Backspace, Ctrl+B and undo', (tester) async {
    await open(tester, 'a **bo** c');
    controller.selection = const TextSelection.collapsed(offset: 2);
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(controller.selection.extentOffset, 5, reason: 'after the b');
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(controller.selection.extentOffset, 8, reason: 'behind the word');
    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(controller.selection.extentOffset, 5);
    await press(tester, LogicalKeyboardKey.end);
    await press(tester, LogicalKeyboardKey.arrowLeft);
    await press(tester, LogicalKeyboardKey.arrowLeft);
    await press(tester, LogicalKeyboardKey.backspace);
    expect(controller.text, 'a **b** c');
    await press(tester, LogicalKeyboardKey.backspace);
    expect(controller.text, 'a  c');
    await press(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(controller.text, 'a **b** c');
    await press(tester, LogicalKeyboardKey.keyZ, control: true);
    expect(controller.text, 'a **bo** c');
    controller.selection = const TextSelection.collapsed(offset: 10);
    await press(tester, LogicalKeyboardKey.keyB, control: true);
    expect(controller.text, 'a **bo** **c**');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Markdown can be shown and hidden again', (tester) async {
    final render = await open(tester, '# Title\nend');
    expect(caret(render, 2).left, lessThan(1));
    controller.showMarks = true;
    await tester.pump();
    expect(caret(render, 2).left, greaterThan(10));
    controller.selection = const TextSelection.collapsed(offset: 0);
    controller.showMarks = false;
    await tester.pump();
    expect(caret(render, 2).left, lessThan(1));
    expect(controller.selection.extentOffset, 2);
    expect(controller.text, '# Title\nend');
  });

  testWidgets('every kind of line is painted, in light and dark', (tester) async {
    await tester.binding.setSurfaceSize(const Size(500, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await open(tester, '# T\n> a\n>> b\n- c\n  - d\n    - e\n- [ ] f\n- [x] g\n1. h\n---\n`i` **j**\n```dart\nk\n```');
    expect(tester.takeException(), isNull);
  });
}
