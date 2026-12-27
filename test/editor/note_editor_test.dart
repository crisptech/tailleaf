import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tailleaf/editor/markdown_controller.dart';
import 'package:tailleaf/editor/note_editor.dart';

import '../../bench/note_generator.dart';

// Complete, so that neither editor mixes in a style of its own.
const _style = TextStyle(
  inherit: false,
  fontSize: 16,
  height: 1.5,
  color: Color(0xFF111111),
  textBaseline: TextBaseline.alphabetic,
);

Widget _app(Widget editor) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        extensions: const [
          MarkdownStyles(
            marker: Color(0xFF888888),
            accent: Color(0xFF006644),
            onAccent: Color(0xFFFFFFFF),
            line: Color(0xFFCCCCCC),
            quote: Color(0xFF555555),
            codeBackground: Color(0xFFEEEEEE),
          ),
        ],
      ),
      home: Scaffold(body: RepaintBoundary(key: const Key('page'), child: editor)),
    );

Widget _ours(MarkdownController controller, [ScrollController? scroll]) =>
    NoteEditor(controller: controller, scrollController: scroll, style: _style, autofocus: true);

/// The class [ParagraphEditableText] replaces, set up the way [NoteEditor] does.
Widget _flutters(MarkdownController controller, [ScrollController? scroll]) => Builder(
      builder: (context) {
        final cursor = Theme.of(context).colorScheme.primary;
        return Padding(
          padding: const EdgeInsets.all(24),
          child: EditableText(
            controller: controller,
            scrollController: scroll,
            focusNode: _focus,
            autofocus: true,
            style: _style,
            strutStyle: StrutStyle.disabled,
            selectionHeightStyle: ui.BoxHeightStyle.max,
            maxLines: null,
            expands: true,
            cursorColor: cursor,
            backgroundCursorColor: const Color(0xFF808080),
            selectionColor: cursor.withValues(alpha: 0.4),
            scrollPadding: const EdgeInsets.all(32),
            rendererIgnoresPointer: true,
            selectionControls: desktopTextSelectionHandleControls,
          ),
        );
      },
    );

late FocusNode _focus;
typedef _Make = Widget Function(MarkdownController, [ScrollController?]);

void main() {
  setUp(() => _focus = FocusNode());
  tearDown(() => _focus.dispose());

  /// Presses the same keys in one editor and returns what it held after each.
  Future<List<(String, String, TextSelection)>> press(WidgetTester tester, _Make make, int seed) async {
    final note = '${generateNote(bytes: 3000, seed: seed)}\n\nThe last line.';
    final controller = MarkdownController(text: note, showMarks: true)
      ..selection = const TextSelection.collapsed(offset: 700);
    await tester.pumpWidget(_app(make(controller)));
    await tester.pump();
    final random = Random(seed);
    const keys = [
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.home,
      LogicalKeyboardKey.end,
      LogicalKeyboardKey.pageUp,
      LogicalKeyboardKey.pageDown,
      LogicalKeyboardKey.backspace,
      LogicalKeyboardKey.delete,
    ];
    final states = <(String, String, TextSelection)>[];
    for (var i = 0; i < 250; i++) {
      if (i % 25 == 24) {
        // A fresh note: the keys may well have deleted all of it.
        controller.value = TextEditingValue(
          text: note,
          selection: TextSelection.collapsed(offset: random.nextInt(note.length)),
        );
        await tester.pump();
      }
      final key = keys[random.nextInt(keys.length)];
      final shift = random.nextInt(4) == 0;
      final control = random.nextInt(4) == 0;
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      final name = '${shift ? 'Shift+' : ''}${control ? 'Ctrl+' : ''}${key.keyLabel}';
      states.add((name, controller.text, controller.selection));
    }
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    return states;
  }

  testWidgets('750 random keys do the same as in the Flutter editor', (tester) async {
    for (final seed in [1, 2, 3]) {
      final ours = await press(tester, _ours, seed);
      final flutters = await press(tester, _flutters, seed);
      expect(ours.map((s) => s.$3).toSet().length, greaterThan(50), reason: 'keys had no effect');
      for (var i = 0; i < ours.length; i++) {
        String show((String, String, TextSelection) state) {
          final (_, text, selection) = state;
          final at = selection.extentOffset;
          return '${selection.baseOffset}..$at ${selection.affinity.name} near '
              '"${text.substring(max(0, at - 15), at)}|'
              '${text.substring(at, min(text.length, at + 15))}"';
        }

        final before = i == 0 ? 'start' : show(ours[i - 1]);
        final same = ours[i].$2 == flutters[i].$2 && ours[i].$3 == flutters[i].$3;
        expect(same, isTrue,
            reason: 'seed $seed, key $i ${ours[i].$1} from $before\n'
                'ours    ${show(ours[i])}\nflutter ${show(flutters[i])}');
      }
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('draws the same pixels as the Flutter editor', (tester) async {
    Future<Uint8List> shot(_Make make, String text, TextSelection selection, double at) async {
      final controller = MarkdownController(text: text, showMarks: true)..selection = selection;
      final scroll = ScrollController();
      await tester.pumpWidget(_app(make(controller, scroll)));
      await tester.pump();
      scroll.jumpTo(at * scroll.position.maxScrollExtent);
      await tester.pump();
      final page = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('page')));
      final bytes = await tester.runAsync(() async {
        final image = await page.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data!.buffer.asUint8List();
      });
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      scroll.dispose();
      return bytes!;
    }

    final note = generateNote(bytes: 6000, seed: 4);
    for (final selection in [
      const TextSelection.collapsed(offset: 40),
      const TextSelection(baseOffset: 30, extentOffset: 900),
      TextSelection(baseOffset: 0, extentOffset: note.length),
    ]) {
      for (final at in [0.0, 0.5, 1.0]) {
        final ours = await shot(_ours, note, selection, at);
        final flutters = await shot(_flutters, note, selection, at);
        expect(ours.toSet().length, greaterThan(2), reason: 'blank picture');
        var different = 0;
        for (var i = 0; i < ours.length; i += 4) {
          if (ours[i] != flutters[i] ||
              ours[i + 1] != flutters[i + 1] ||
              ours[i + 2] != flutters[i + 2]) {
            different++;
          }
        }
        expect(different, 0, reason: '$selection scrolled to $at');
      }
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('typing from the keyboard, undo and tapping work', (tester) async {
    final controller = MarkdownController(text: 'first\n\nthird', showMarks: true);
    addTearDown(controller.dispose);
    await tester.pumpWidget(_app(_ours(controller)));
    // Undo records a state only after a pause.
    await tester.pump(const Duration(seconds: 1));
    tester.testTextInput.enterText('first\nsecond\nthird');
    await tester.pump(const Duration(seconds: 1));
    expect(controller.text, 'first\nsecond\nthird');

    final box = tester.getTopLeft(find.byType(ParagraphEditableText));
    await tester.tapAt(box + const Offset(400, 36));
    await tester.pump(const Duration(milliseconds: 600));
    expect(controller.selection.extentOffset, 12, reason: 'end of the second line');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump(const Duration(seconds: 1));
    expect(controller.text, 'first\n\nthird');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  /// The handles a finger can grab, by where they are on the screen.
  List<Offset> handles(WidgetTester tester) => [
        for (final element in find.byType(CompositedTransformFollower).evaluate())
          for (final fade in find
              .descendant(
                of: find.byElementPredicate((e) => e == element),
                matching: find.byType(FadeTransition),
              )
              .evaluate())
            if ((fade.widget as FadeTransition).opacity.value > 0)
              (fade.renderObject! as RenderBox).localToGlobal(Offset.zero),
      ];

  testWidgets('a long press on Android selects a word with two handles', (tester) async {
    Future<(TextSelection, int)> hold(Widget Function(MarkdownController) make) async {
      final controller = MarkdownController(text: 'first word\nsecond line here', showMarks: true);
      await tester.pumpWidget(_app(make(controller)));
      await tester.pump(const Duration(seconds: 1));
      tester.testTextInput.enterText('first word\nsecond line here, typed');
      await tester.pump(const Duration(seconds: 1));
      await tester.longPressAt(const Offset(60, 36));
      await tester.pump(const Duration(seconds: 1));
      final result = (controller.selection, handles(tester).length);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      return result;
    }

    final flutters = await hold((controller) => TextField(
          controller: controller,
          style: _style,
          strutStyle: StrutStyle.disabled,
          maxLines: null,
          expands: true,
          autofocus: true,
          decoration: const InputDecoration(
            border: InputBorder.none,
            contentPadding: EdgeInsets.all(24),
          ),
        ));
    final ours = await hold(_ours);
    expect(flutters.$1, const TextSelection(baseOffset: 0, extentOffset: 5));
    expect(ours, flutters);
    expect(ours.$2, 2);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
