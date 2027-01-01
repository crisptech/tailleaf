import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/app/app.dart';
import 'package:tailleaf/app/picture_view.dart';
import 'package:tailleaf/app/settings.dart';
import 'package:tailleaf/editor/note_editor.dart';
import 'package:tailleaf/vault/picture_name.dart';
import 'package:tailleaf/vault/pictures.dart';
import 'package:tailleaf/vault/vault.dart';

import '../editor/picture_test.dart' show png;
import '../vault/fake_pictures.dart';
import 'direct_store.dart';

void main() {
  late Directory temp;
  late Directory root;

  /// What the system answers when something is pasted.
  late Future<Object?> Function() pasted;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tailleaf_test');
    root = Directory(p.join(temp.path, 'notes'))..createSync();
    pasted = () async => null;
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Future<void> start(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(1100, 700)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const channel = MethodChannel('tailleaf/device');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        channel, (call) async => call.method == 'pastePictures' ? pasted() : null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => switch (call.method) {
          'Clipboard.getData' => {'text': 'plain'},
          'Clipboard.hasStrings' => {'value': false},
          _ => null,
        });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(TailleafApp(
      settings: Settings(data: Directory(p.join(temp.path, 'data')), defaultFolder: root.path),
      install: (_, _) async => null,
      openStore: (_, _, _) async =>
          DirectStore(Vault(root, File(p.join(temp.path, 'index.db')))),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester, String title) async {
    await tester.tap(find.text(title).first);
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getBottomRight(find.byType(NoteEditor)) - const Offset(60, 60));
    await tester.pumpAndSettle();
  }

  Future<void> paste(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  File at(String path) => File(p.join(root.path, path));
  String text(WidgetTester tester) =>
      tester.widget<NoteEditor>(find.byType(NoteEditor)).controller.text;
  Map<String, Object> answer(List<Uint8List> pictures, [int failed = 0]) =>
      {'pictures': pictures, 'failed': failed};

  const windows = TargetPlatformVariant({TargetPlatform.windows});

  testWidgets('Ctrl+V puts a copied picture into the note and its file into the folder',
      (tester) async {
    await start(tester);
    await tester.tap(find.text('New note').first);
    await tester.pumpAndSettle();
    tester.testTextInput.enterText('Garden');
    await tester.pump();
    final picture = fakePicture(1);
    pasted = () async => answer([picture]);
    await paste(tester);
    final name = Pictures.nameOf(picture)!;
    expect(text(tester), 'Garden\n${name.markdown}\n');
    expect(at(name.path).readAsBytesSync(), picture);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(at('Garden.md').readAsStringSync(), 'Garden\n${name.markdown}\n');

    pasted = () async => null;
    await paste(tester);
    expect(text(tester), 'Garden\n${name.markdown}\nplain');
    await close(tester);
  }, variant: windows);

  testWidgets('files that are no pictures are named as such, and the rest goes in',
      (tester) async {
    at('one.md').writeAsStringSync('One');
    await start(tester);
    await open(tester, 'One');
    final picture = fakePicture(2, jpeg: true);
    pasted = () async => answer([picture], 2);
    await paste(tester);
    expect(text(tester), contains(Pictures.nameOf(picture)!.markdown));
    expect(find.text('2 files are not pictures that Tailleaf can read.'), findsOneWidget);
    await close(tester);
  }, variant: windows);

  testWidgets('a picture never lands in another note', (tester) async {
    at('one.md').writeAsStringSync('One');
    at('two.md').writeAsStringSync('Two');
    await start(tester);
    await open(tester, 'One');
    final slow = Completer<Object?>();
    pasted = () => slow.future;
    await paste(tester);
    await open(tester, 'Two');
    slow.complete(answer([fakePicture(3)]));
    await tester.pumpAndSettle();
    expect(text(tester), 'Two');
    expect(at('one.md').readAsStringSync(), 'One');
    expect(Directory(p.join(root.path, PictureName.folder)).existsSync(), isFalse);
    await close(tester);
  }, variant: windows);

  testWidgets('the menu can add and paste pictures', (tester) async {
    at('one.md').writeAsStringSync('One');
    await start(tester);
    await open(tester, 'One');
    final picture = fakePicture(4);
    pasted = () async => answer([picture]);
    await tester.tapAt(tester.getCenter(find.byType(NoteEditor)), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Add picture'), findsOneWidget);
    await tester.tap(find.text('Paste'));
    await tester.pumpAndSettle();
    expect(find.text('Add picture'), findsNothing);
    expect(text(tester), contains(Pictures.nameOf(picture)!.markdown));
    await close(tester);
  }, variant: windows);

  testWidgets('a click shows a picture large, and Escape goes back', (tester) async {
    final picture = (await tester.runAsync(() => png(300, 200)))!;
    final broken = fakePicture(5, width: 300, height: 200);
    final names = [Pictures.nameOf(picture)!, Pictures.nameOf(broken)!];
    Directory(p.join(root.path, PictureName.folder)).createSync();
    at(names[0].path).writeAsBytesSync(picture);
    at(names[1].path).writeAsBytesSync(broken);
    at('one.md').writeAsStringSync('One\n${names[0].markdown}\n${names[1].markdown}');
    await start(tester);
    await open(tester, 'One');
    final editor = tester.getTopLeft(find.byType(ParagraphEditableText));
    Future<void> look(double y) async {
      await tester.tapAt(editor + Offset(100, y));
      for (var i = 0; i < 5; i++) {
        await tester.pumpAndSettle();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      }
      await tester.pumpAndSettle();
    }

    await look(130);
    expect(find.byType(PictureView), findsOneWidget);
    final shown = tester.widget<RawImage>(
        find.descendant(of: find.byType(PictureView), matching: find.byType(RawImage)));
    expect(shown.image!.width, 300);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(PictureView), findsNothing);

    await look(350);
    expect(find.text('This picture cannot be opened.'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(PictureView), findsNothing);
    await close(tester);
  }, variant: windows);

  testWidgets('the clock above the app can be read again after a picture was shown',
      (tester) async {
    final broken = fakePicture(5, width: 300, height: 200);
    final name = Pictures.nameOf(broken)!;
    Directory(p.join(root.path, PictureName.folder)).createSync();
    at(name.path).writeAsBytesSync(broken);
    at('one.md').writeAsStringSync('One\n${name.markdown}');
    await start(tester);
    await tester.tap(find.text('One').first);
    await tester.pumpAndSettle();
    Brightness? icons() => SystemChrome.latestStyle?.statusBarIconBrightness;
    expect(icons(), Brightness.dark);
    await tester.tapAt(tester.getTopLeft(find.byType(ParagraphEditableText)) + const Offset(100, 130));
    await tester.pumpAndSettle();
    expect(find.byType(PictureView), findsOneWidget);
    expect(icons(), Brightness.light);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(icons(), Brightness.dark);
    await close(tester);
  });
}
