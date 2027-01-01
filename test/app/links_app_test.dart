import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/app/app.dart';
import 'package:tailleaf/app/note_list.dart';
import 'package:tailleaf/app/settings.dart';
import 'package:tailleaf/editor/format_bar.dart';
import 'package:tailleaf/editor/markdown_controller.dart';
import 'package:tailleaf/editor/note_editor.dart';
import 'package:tailleaf/vault/vault.dart';

import 'direct_store.dart';

void main() {
  late Directory temp;
  late Directory root;
  late Settings settings;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tailleaf_test');
    root = Directory(p.join(temp.path, 'notes'))..createSync();
    settings = Settings(data: Directory(p.join(temp.path, 'data')), defaultFolder: root.path);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  void write(String path, String text) =>
      File(p.join(root.path, path))..createSync(recursive: true)..writeAsStringSync(text);
  String read(String path) => File(p.join(root.path, path)).readAsStringSync();

  Future<void> start(WidgetTester tester, {Size size = const Size(1100, 700)}) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(TailleafApp(
      settings: settings,
      install: (_, _) async => fail('nothing to install'),
      openStore: (_, _, _) async =>
          DirectStore(Vault(root, File(p.join(temp.path, 'index.db')))),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }

  MarkdownController editor(WidgetTester tester) =>
      tester.widget<NoteEditor>(find.byType(NoteEditor)).controller;

  /// As the keyboard sends it, letter by letter.
  Future<void> type(WidgetTester tester, String keys) async {
    if (!editor(tester).selection.isValid) {
      // At the end, where a click below the text puts the cursor.
      await tester.tapAt(tester.getBottomLeft(find.byType(NoteEditor)) + const Offset(60, -20));
      editor(tester).selection = TextSelection.collapsed(offset: editor(tester).text.length);
      await tester.pumpAndSettle();
    }
    for (final key in keys.characters) {
      final value = editor(tester).value, at = value.selection;
      tester.testTextInput.updateEditingValue(TextEditingValue(
        text: value.text.replaceRange(at.start, at.end, key),
        selection: TextSelection.collapsed(offset: at.start + key.length),
      ));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, String title) => tap(
      tester, find.descendant(of: find.byType(NoteListPane), matching: find.text(title)).first);

  Future<void> key(WidgetTester tester, LogicalKeyboardKey key, {LogicalKeyboardKey? held}) async {
    if (held != null) await tester.sendKeyDownEvent(held);
    await tester.sendKeyEvent(key);
    if (held != null) await tester.sendKeyUpEvent(held);
    await tester.pumpAndSettle();
  }

  /// Where the letter at [offset] of the note is on the screen.
  Offset place(WidgetTester tester, int offset) {
    final render = tester
        .state<EditableTextState>(find.descendant(
            of: find.byType(NoteEditor), matching: find.byType(ParagraphEditableText)))
        .renderEditable;
    return render.localToGlobal(
        render.getLocalRectForCaret(TextPosition(offset: offset)).center + const Offset(3, 0));
  }

  Future<void> click(WidgetTester tester, int offset) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tapAt(place(tester, offset), kind: PointerDeviceKind.mouse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  final windows = TargetPlatformVariant.only(TargetPlatform.windows);
  final android = TargetPlatformVariant.only(TargetPlatform.android);
  Finder offered(String text) =>
      find.descendant(of: find.byType(NoteEditor), matching: find.text(text));

  testWidgets('a link is typed, chosen with the keyboard, followed, and Back returns',
      (tester) async {
    write('Garden.md', '# Garden\nbasil');
    write('Garage.md', '# Garage\ntools');
    write('old name.md', '# Roses\nred');
    write('Start.md', '# Start\n');
    await start(tester);
    await open(tester, 'Start');
    await type(tester, 'see [[');
    expect(offered('Garden'), findsOneWidget);
    expect(offered('Start'), findsNothing, reason: 'not to itself');
    await type(tester, 'ga');
    expect(offered('Roses'), findsNothing);
    expect(offered('New note "ga"'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowDown);
    final second = editor(tester).selection;
    expect(second.extentOffset, editor(tester).text.length, reason: 'the cursor stays');
    await key(tester, LogicalKeyboardKey.enter);
    expect(editor(tester).text, matches(RegExp(r'^# Start\nsee \[\[Gar(den|age)\]\]$')));
    expect(offered('New note "ga"'), findsNothing);

    await type(tester, ' [[ros');
    await key(tester, LogicalKeyboardKey.tab);
    expect(editor(tester).text, endsWith(']] [[old name|Roses]]'));
    await click(tester, editor(tester).text.indexOf('Roses') + 1);
    expect(editor(tester).text, '# Roses\nred');
    expect(read('Start.md'), endsWith('[[old name|Roses]]'));
    expect(find.byTooltip('Linked from 1 note'), findsOneWidget);

    await key(tester, LogicalKeyboardKey.arrowLeft, held: LogicalKeyboardKey.altLeft);
    expect(editor(tester).text, startsWith('# Start'));
    expect(find.byTooltip('Back (Alt+Left)'), findsNothing);

    // The list of notes that link here leads back as well.
    await open(tester, 'Roses');
    await tap(tester, find.byTooltip('Linked from 1 note'));
    await tap(tester, find.widgetWithText(PopupMenuItem<String>, 'Start'));
    expect(editor(tester).text, startsWith('# Start'));
    await tap(tester, find.byTooltip('Back (Alt+Left)'));
    expect(editor(tester).text, '# Roses\nred');
    await close(tester);
  }, variant: windows);

  testWidgets('Ctrl+N can be typed in at once, also if a note was open', (tester) async {
    write('Start.md', '# Start');
    await start(tester);
    await open(tester, 'Start');
    await key(tester, LogicalKeyboardKey.keyN, held: LogicalKeyboardKey.controlLeft);
    expect(FocusManager.instance.primaryFocus!.context!.findAncestorWidgetOfExactType<NoteEditor>(),
        isNotNull);
    await type(tester, 'one');
    expect(editor(tester).text, 'one');
    // While the cursor is in a note.
    await key(tester, LogicalKeyboardKey.keyN, held: LogicalKeyboardKey.controlLeft);
    expect(editor(tester).text, '');
    // Without a click in between.
    tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: 'two', selection: TextSelection.collapsed(offset: 3)));
    await tester.pumpAndSettle();
    expect(editor(tester).text, 'two');
    await close(tester);
  }, variant: windows);

  testWidgets('Escape closes the list until the next link', (tester) async {
    write('Garden.md', '# Garden');
    write('Start.md', 'a');
    await start(tester);
    await open(tester, 'a');
    await type(tester, ' [[g');
    expect(offered('Garden'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(offered('Garden'), findsNothing);
    await type(tester, 'a');
    expect(offered('Garden'), findsNothing);
    await type(tester, ' [[g');
    expect(offered('Garden'), findsOneWidget);
    await close(tester);
  }, variant: windows);

  testWidgets('a link to a note that does not exist begins it, and saves nothing yet',
      (tester) async {
    write('Start.md', '# Start\n[[Trip: day 1]] x');
    await start(tester);
    await open(tester, 'Start');
    await click(tester, 14);
    expect(editor(tester).text, '# Trip: day 1\n');
    await key(tester, LogicalKeyboardKey.arrowLeft, held: LogicalKeyboardKey.altLeft);
    expect(editor(tester).text, startsWith('# Start'));
    expect(root.listSync().length, 1);

    await click(tester, 14);
    await type(tester, 'sun');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(read('Trip day 1.md'), '# Trip: day 1\nsun');
    expect(find.byTooltip('Linked from 1 note'), findsOneWidget);
    await open(tester, 'Start');
    await click(tester, 14);
    expect(editor(tester).text, '# Trip: day 1\nsun');
    await close(tester);
  }, variant: windows);

  testWidgets('a note that begins with a link does not take the name of the other one',
      (tester) async {
    await start(tester);
    await tap(tester, find.text('New note'));
    await type(tester, '[[Idea');
    await key(tester, LogicalKeyboardKey.enter);
    expect(editor(tester).text, '[[Idea]]');
    await click(tester, 4);
    expect(editor(tester).text, '# Idea\n');
    await type(tester, 'big');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(read('Idea.md'), '# Idea\nbig');
    expect(read('Idea note.md'), '[[Idea]]');
    await tap(tester, find.byTooltip('Linked from 1 note'));
    await close(tester);
  }, variant: windows);

  testWidgets('tags: offered, never chosen by Enter alone, and searched', (tester) async {
    write('a.md', 'Cake #food');
    write('b.md', 'Pie #foodie #food/sweet');
    write('c.md', 'Start');
    await start(tester);
    await open(tester, 'Start');
    await type(tester, ' #foo');
    expect(offered('#food'), findsOneWidget);
    expect(offered('#foodie'), findsOneWidget);
    await type(tester, '\n');
    expect(editor(tester).text, 'Start #foo\n');
    await type(tester, '#foo');
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.enter);
    expect(editor(tester).text, 'Start #foo\n#food');
    expect(offered('#foodie'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    await click(tester, 13);
    final search = find.descendant(of: find.byType(NoteListPane), matching: find.byType(TextField));
    expect(tester.widget<TextField>(search).controller!.text, '#food ');
    expect(find.text('3 of 3 notes'), findsOneWidget);

    await tester.enterText(search, '#');
    await tester.pumpAndSettle();
    expect(find.text('4 tags'), findsOneWidget);
    expect(find.text('#foodie'), findsOneWidget);
    await tester.enterText(search, 'pie #foodi');
    await tester.pumpAndSettle();
    await tap(tester, find.text('#foodie'));
    expect(tester.widget<TextField>(search).controller!.text, 'pie #foodie ');
    expect(find.text('1 of 3 notes'), findsOneWidget);
    await close(tester);
  }, variant: windows);

  testWidgets('on a phone: the button, a tap, and Back', (tester) async {
    write('Garden.md', '# Garden\nbasil #herb');
    write('Start.md', '# Start\n');
    await start(tester, size: const Size(400, 800));
    await open(tester, 'Start');
    await tester.tapAt(place(tester, 8));
    await tester.pumpAndSettle();
    await type(tester, 'x ');
    await tap(tester,
        find.descendant(of: find.byType(FormatBar), matching: find.byTooltip('Link to a note')));
    expect(editor(tester).text, '# Start\nx [[');
    expect(tester.testTextInput.isVisible, isTrue);
    await tap(tester, offered('Garden'));
    expect(editor(tester).text, '# Start\nx [[Garden]]');
    expect(tester.testTextInput.isVisible, isTrue);

    await type(tester, ' [[gar');
    // Enter of a phone's keyboard comes as text.
    await type(tester, '\n');
    expect(editor(tester).text, '# Start\nx [[Garden]] [[Garden]]');

    await tester.tapAt(place(tester, 14));
    await tester.pumpAndSettle();
    expect(editor(tester).text, '# Garden\nbasil #herb');
    expect(tester.testTextInput.isVisible, isFalse, reason: 'it is there to be read');
    expect(find.byType(FormatBar), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(editor(tester).text, startsWith('# Start'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(NoteEditor), findsNothing);

    await open(tester, 'Garden');
    await tester.tapAt(place(tester, 18));
    await tester.pumpAndSettle();
    expect(find.byType(NoteEditor), findsNothing);
    expect(find.text('1 of 2 notes'), findsOneWidget);
    await close(tester);
  }, variant: android);

  testWidgets('the list fits: at the bottom, on a small screen, with huge letters',
      (tester) async {
    for (var i = 0; i < 9; i++) {
      write('Note $i.md', '# Note $i');
    }
    write('Start.md', '# Start\n${'line\n' * 30}');
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await start(tester, size: const Size(360, 420));
    await open(tester, 'Start');
    editor(tester).selection = TextSelection.collapsed(offset: editor(tester).text.length);
    await tester.tapAt(tester.getBottomLeft(find.byType(NoteEditor)) + const Offset(40, -30));
    await tester.pumpAndSettle();
    await type(tester, '[[n');
    final list = tester.getRect(
        find.descendant(of: find.byType(NoteEditor), matching: find.byType(Material)).first);
    final editorBox = tester.getRect(find.byType(NoteEditor));
    expect(editorBox.contains(list.topLeft) && editorBox.contains(list.bottomRight), isTrue,
        reason: '$list in $editorBox');
    expect(offered('New note "n"'), findsOneWidget);
    // Enter takes the row that looks chosen, also if others have no room.
    final notes = find.descendant(
        of: find.byType(NoteEditor), matching: find.textContaining(RegExp(r'^Note \d$')));
    expect(notes.evaluate().length, inInclusiveRange(1, 4));
    await key(tester, LogicalKeyboardKey.arrowUp);
    await type(tester, '\n');
    expect(editor(tester).text, contains('[[n]]'));
    await close(tester);
  }, variant: android);
}
