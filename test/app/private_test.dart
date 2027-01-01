import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/app/app.dart';
import 'package:tailleaf/app/device.dart' as device;
import 'package:tailleaf/app/private.dart';
import 'package:tailleaf/app/settings.dart';
import 'package:tailleaf/editor/note_editor.dart';
import 'package:tailleaf/sync/letters.dart';
import 'package:tailleaf/sync/replica.dart';
import 'package:tailleaf/sync/sync_book.dart';
import 'package:tailleaf/sync/sync_state.dart';
import 'package:tailleaf/vault/boxes.dart';
import 'package:tailleaf/vault/key_file.dart';
import 'package:tailleaf/vault/note_store.dart';
import 'package:tailleaf/vault/note_links.dart';
import 'package:tailleaf/vault/vault.dart';

import 'direct_store.dart';

/// The normal notes with what moving needs of sync.
class MainStore extends DirectStore {
  MainStore(super.vault, File book) {
    final replica = Replica(vault..refresh(), SyncBook.open(book), announce: (_, _) {});
    sync = ReplicaSync(replica);
  }

  ReplicaSync get replicaSync => sync! as ReplicaSync;

  @override
  Future<void> stop() async {
    replicaSync.replica.book.close();
    await super.stop();
  }
}

class ReplicaSync implements SyncControl {
  ReplicaSync(this.replica);

  final Replica replica;
  final calls = <String>[];
  final _letters = StreamController<String>.broadcast();

  @override
  SyncState? get state => const SyncState();
  @override
  Stream<SyncState> get states => const Stream.empty();
  @override
  Stream<String> get letters => _letters.stream;
  @override
  Future<void> lettersChanged() async => calls.add('letters');
  @override
  Future<bool> moveAway(MovingNote note, String letter) async =>
      replica.moveAway(note.path, note.hash, letter);
  @override
  Future<void> movedAway() async => replica.scrub();
  @override
  Object? noSuchMethod(Invocation invocation) => Future<void>.value();
}

/// The real private folder without its isolate.
class DirectBox extends DirectStore implements PrivateStore {
  DirectBox(super.vault, this.box, this._keys, this._home) {
    vault.refresh();
    letters = Letters(vault, LetterStore(_home), box, _keys,
        name: 'PC', mobile: false, onWritten: () => _written.add(null));
  }

  @override
  final String box;
  final LetterKeys _keys;
  final Directory _home;
  late final Letters letters;
  final _written = StreamController<void>.broadcast();

  @override
  void afterWrite() => letters.scan();
  @override
  Stream<void> get written => _written.stream;
  @override
  Future<void> readLetters() async => letters.read();
  @override
  Future<String> moveIn(MovingNote note) async =>
      letters.moveIn(note.path, note.bytes, note.modified, note.pictures);
  @override
  Future<void> stop() async {
    letters
      ..scan()
      ..close();
    await super.stop();
  }
}

class DirectAccess implements PrivateAccess {
  final sodium = loadSodium();
  DirectBox? last;
  int finds = 0;

  Boxes _boxes(Settings s) => Boxes(Directory(s.boxes));

  @override
  Future<List<String>> find(Settings s, String word) async {
    finds++;
    return _boxes(s).find(sodium, word);
  }

  @override
  Future<String> make(Settings s, String word, String passphrase) async =>
      _boxes(s).make(sodium, word, passphrase).$2;
  @override
  Future<String> change(
          Settings s, String box, String secret, String passphrase, String? word) async =>
      _boxes(s).change(sodium, box, secret, passphrase, word: word);
  @override
  Future<KeptKey> key(Settings s, String box, String secret) async =>
      _boxes(s).key(box)!.keep(sodium, secret);
  @override
  Future<PrivateStore> open(Settings s, List<String> boxes, {String? secret, KeptKey? key}) async {
    final file = _boxes(s).key(boxes.single)!;
    final data = key == null ? file.unlock(sodium, secret!) : file.unlockKept(sodium, key);
    final place = _boxes(s).place(boxes.single);
    return last = DirectBox(
      Vault(Directory(place.root), File(VaultPlace.sealed(place.index)),
          keys: VaultKeys(sodium, data)),
      boxes.single,
      LetterKeys(sodium, data),
      Directory(s.boxes),
    );
  }
}

void main() {
  const word = 'Red Lamp', pin = '482913';
  late Directory temp;
  late Settings settings;
  late MainStore store;
  late DirectAccess access;
  KeyFile.memory = Boxes.wordMemory = 64 << 10;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tailleaf_test');
    settings = Settings(
        data: Directory(p.join(temp.path, 'data')), defaultFolder: p.join(temp.path, 'notes'));
    access = DirectAccess();
    Vault(Directory(settings.folder), File(settings.indexFile))
      ..put('Zanzibar.md', utf8.encode('# Zanzibar\n\nquokka'), DateTime(2026))
      ..put('Milk.md', utf8.encode('# Milk\n\nbread'), DateTime(2025))
      ..close();
  });
  tearDown(() {
    device.isMobile = false;
    temp.deleteSync(recursive: true);
  });

  Future<void> start(WidgetTester tester, {Size size = const Size(1100, 900)}) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(TailleafApp(
      key: UniqueKey(),
      settings: settings,
      privateAccess: access,
      openStore: (s, _, _) async => store = MainStore(
          Vault(Directory(s.folder), File(s.indexFile)), File(s.syncFile)),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.pumpAndSettle();
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  Finder field(String label) => find.widgetWithText(TextField, label);

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(field('Search'), text);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  Future<void> unlock(WidgetTester tester, [String secret = pin]) async {
    await search(tester, word);
    await tester.enterText(field('PIN or passphrase'), secret);
    await tap(tester, find.widgetWithText(FilledButton, 'Unlock'));
  }

  void make() => Boxes(Directory(settings.boxes)).make(access.sodium, word, pin);

  Future<void> say(WidgetTester tester, String method) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage('tailleaf/device',
        const StandardMethodCodec().encodeMethodCall(MethodCall(method)), (_) {});
    await tester.pumpAndSettle();
  }

  MarkdownText editor(WidgetTester tester) =>
      MarkdownText(tester.widget<NoteEditor>(find.byType(NoteEditor)));

  /// Every file that shows one of [words], or has it in its name.
  List<String> readable(Iterable<String> words) => [
        for (final f in temp.listSync(recursive: true).whereType<File>())
          if (words.any(
              '${f.path} ${latin1.decode(f.readAsBytesSync())}'.toLowerCase().contains))
            f.path,
      ];

  testWidgets('made, opened with the word, written in, locked, and nothing shows it',
      (tester) async {
    await start(tester);
    await press(tester, LogicalKeyboardKey.comma);
    await tap(tester, find.text('Make a private folder'));
    final button = find.widgetWithText(FilledButton, 'Make folder');
    await tester.enterText(field('Secret word'), 'abc');
    await tap(tester, button);
    expect(find.textContaining('at least 4 letters'), findsOneWidget);
    await tester.enterText(field('Secret word'), word);
    await tester.enterText(field('PIN or passphrase'), '12345');
    await tap(tester, button);
    expect(find.text('A PIN needs at least 6 digits.'), findsOneWidget);
    await tester.enterText(field('PIN or passphrase'), pin);
    await tap(tester, button);
    expect(find.text('The two are not the same.'), findsOneWidget);
    await tester.enterText(field('Repeat it'), pin);
    await tap(tester, button);
    expect(find.text('Save your recovery key'), findsOneWidget);
    final recovery = tester.widget<SelectableText>(find.byType(SelectableText)).data!;
    await tap(tester, find.text('I have saved it'));
    await tap(tester, find.widgetWithText(FilledButton, 'Done'));
    expect(store.replicaSync.calls, contains('letters'), reason: 'paired devices get the key file');

    await search(tester, 'another word');
    expect(find.text('Private notes'), findsNothing);
    expect(find.text('No note has all of these words.'), findsOneWidget);
    await search(tester, ' red  lamp');
    expect(find.text('Private notes'), findsOneWidget);
    expect(find.text('Zanzibar'), findsNothing);
    await tap(tester, find.text('Back'));
    expect(find.text('Zanzibar'), findsWidgets);
    expect(tester.widget<TextField>(field('Search')).controller!.text, isEmpty);

    await unlock(tester, '000000');
    expect(find.textContaining('That is not the passphrase'), findsOneWidget);
    await tester.enterText(field('PIN or passphrase'), recovery);
    await tap(tester, find.widgetWithText(FilledButton, 'Unlock'));
    expect(find.text('Private'), findsOneWidget);
    expect(find.text('Zanzibar'), findsNothing);
    await press(tester, LogicalKeyboardKey.keyN);
    editor(tester).text = '# Orchid\n\nvery secret';
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Orchid'), findsWidgets);
    expect(access.last!.letters.store.all(access.last!.box), hasLength(1));
    // The word opens nothing in here, and a search finds the note.
    final finds = access.finds;
    await search(tester, 'secret');
    expect(access.finds, finds);

    editor(tester).text = '# Orchid\n\nvery secret, typed just now';
    await press(tester, LogicalKeyboardKey.keyL);
    expect(find.text('Zanzibar'), findsWidgets);
    expect(find.text('Orchid'), findsNothing);
    await search(tester, 'orchid');
    expect(find.text('No note has all of these words.'), findsOneWidget);
    expect(readable(['orchid', 'very secret', 'red lamp', pin, recovery.toLowerCase()]), isEmpty);

    await unlock(tester);
    expect(editor(tester).text, '# Orchid\n\nvery secret, typed just now');
    await close(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('notes move in, and leave nothing behind', (tester) async {
    make();
    await start(tester);
    await tap(tester, find.text('Zanzibar').first);
    editor(tester).text = '# Zanzibar\n\nquokka and more';
    await tester.pump(const Duration(seconds: 1));
    expect(settings.lastNote, 'Zanzibar.md');
    await unlock(tester);
    await tap(tester, find.text('Move notes here'));
    expect(find.widgetWithText(FilledButton, 'Move'), findsOneWidget);
    await tap(tester, find.descendant(of: find.byType(Dialog), matching: find.text('Zanzibar')));
    await tap(tester, find.widgetWithText(FilledButton, 'Move 1 note'));
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('Zanzibar'), findsWidgets);
    await tap(tester, find.text('Zanzibar').first);
    expect(editor(tester).text, '# Zanzibar\n\nquokka and more');
    await press(tester, LogicalKeyboardKey.keyL);
    expect(find.text('Zanzibar'), findsNothing);
    expect(find.text('Milk'), findsWidgets);
    expect(settings.lastNote, isNull);
    expect(store.vault.trash(), isEmpty);
    await close(tester);
    expect(readable(['zanzibar', 'quokka']), isEmpty);
    expect(readable(['bread']), isNotEmpty, reason: 'the search itself works');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('a note that others link to says so before it moves', (tester) async {
    make();
    File(p.join(settings.folder, 'Shop.md')).writeAsStringSync('# Shop\n[[Milk]] #secrettag');
    await start(tester);
    await unlock(tester);
    await tap(tester, find.text('Move notes here'));
    final milk = find.descendant(of: find.byType(Dialog), matching: find.text('Milk'));
    await tap(tester, milk);
    await tap(tester, find.widgetWithText(FilledButton, 'Move 1 note'));
    expect(find.textContaining('"Shop" links to what you chose'), findsOneWidget);
    // With the note that links to it there is nothing to say.
    await tap(tester, find.descendant(of: find.byType(Dialog), matching: find.text('Shop')));
    expect(find.textContaining('links to what you chose'), findsNothing);
    await tap(tester, find.widgetWithText(FilledButton, 'Move 2 notes'));
    expect(find.byType(Dialog), findsNothing);

    // The folder knows its own links and tags, and the other notes know nothing of them.
    await tap(tester, find.text('Milk').first);
    expect(find.byTooltip('Linked from 1 note'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.keyL);
    expect(store.vault.tags(), isEmpty);
    await close(tester);
    expect(readable(['secrettag']), isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('neither side offers the notes and tags of the other', (tester) async {
    // A word may look like a tag.
    Boxes(Directory(settings.boxes)).make(access.sodium, '#red lamp', pin);
    File(p.join(settings.folder, 'Milk.md')).writeAsStringSync('# Milk\n#openly');
    await start(tester);
    Future<Set<String>> offered(String typed) async {
      final shown = tester.widget<NoteEditor>(find.byType(NoteEditor));
      final kind = typed.startsWith('#') ? LinkKind.tag : LinkKind.note;
      final found = await shown.suggest!(kind, typed.replaceAll('#', ''));
      return {for (final one in found) one.label};
    }

    await search(tester, '#red lamp');
    await tester.enterText(field('PIN or passphrase'), pin);
    await tap(tester, find.widgetWithText(FilledButton, 'Unlock'));
    await press(tester, LogicalKeyboardKey.keyN);
    editor(tester).text = '# Orchid\n\n#hiddentag [[Lilac]]';
    await tester.pump(const Duration(seconds: 1));
    await press(tester, LogicalKeyboardKey.keyN);
    expect(await offered(''), {'Orchid'});
    expect(await offered('#'), {'#hiddentag'});

    await press(tester, LogicalKeyboardKey.keyL);
    await tap(tester, find.text('Zanzibar').first);
    expect(await offered(''), {'Milk'});
    expect(await offered('#'), {'#openly'});
    await search(tester, '#');
    expect(find.text('#openly'), findsWidgets);
    expect(find.text('#hiddentag'), findsNothing);
    await close(tester);
    expect(readable(['hiddentag', 'lilac', 'orchid', 'red lamp']), isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('a note that cannot be moved stays where it was', (tester) async {
    make();
    await start(tester);
    await unlock(tester);
    await tap(tester, find.text('Move notes here'));
    await tap(tester, find.descendant(of: find.byType(Dialog), matching: find.text('Milk')));
    File(p.join(settings.folder, 'Milk.md')).deleteSync();
    await tap(tester, find.widgetWithText(FilledButton, 'Move 1 note'));
    expect(find.textContaining('was not moved'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    await close(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('it closes by itself, but not while it is used', (tester) async {
    make();
    await start(tester);
    final private = find.text('Private');
    await unlock(tester);
    await press(tester, LogicalKeyboardKey.keyN);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(minutes: 4));
      editor(tester).text = 'word $i';
      await tester.pump(const Duration(seconds: 1));
    }
    expect(private, findsOneWidget);
    await tester.pump(const Duration(minutes: 4));
    await tester.tapAt(const Offset(600, 400));
    await tester.pump(const Duration(minutes: 4));
    expect(private, findsOneWidget);
    // A note that cannot be saved is not thrown away.
    access.last!.broken = true;
    editor(tester).text = 'not saved yet';
    await tester.pump(const Duration(minutes: 5, seconds: 1));
    await tester.pump();
    expect(private, findsOneWidget);
    access.last!.broken = false;
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(private, findsNothing);
    expect(find.text('Zanzibar'), findsWidgets);

    // The lock goes away as well.
    await search(tester, word);
    expect(find.text('Private notes'), findsOneWidget);
    await tester.pump(const Duration(minutes: 5, seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Private notes'), findsNothing);

    for (final event in ['hidden', 'lock']) {
      await unlock(tester);
      await press(tester, LogicalKeyboardKey.comma);
      expect(find.text('Private folder'), findsOneWidget);
      await say(tester, event);
      expect(private, findsNothing);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Zanzibar'), findsWidgets);
    }

    // A form does not hold it open, also not after an error.
    for (final tries in [false, true]) {
      await unlock(tester);
      await press(tester, LogicalKeyboardKey.comma);
      await tap(tester, find.text('Change word or passphrase'));
      if (tries) {
        await tester.enterText(field('PIN, passphrase or recovery key'), 'not it at all');
        await tester.enterText(field('New PIN or passphrase'), 'a longer one');
        await tester.enterText(field('Repeat it'), 'a longer one');
        await tap(tester, find.widgetWithText(FilledButton, 'Change'));
        expect(find.textContaining('That is not the passphrase'), findsOneWidget);
      }
      await say(tester, 'lock');
      expect(private, findsNothing);
      expect(find.byType(Dialog), findsNothing);
    }

    // A new recovery key stays until it was saved.
    await unlock(tester);
    await press(tester, LogicalKeyboardKey.comma);
    await tap(tester, find.text('Change word or passphrase'));
    await tester.enterText(field('PIN, passphrase or recovery key'), pin);
    await tester.enterText(field('New PIN or passphrase'), 'a longer one');
    await tester.enterText(field('Repeat it'), 'a longer one');
    await tap(tester, find.widgetWithText(FilledButton, 'Change'));
    expect(find.text('Save your recovery key'), findsOneWidget);
    await say(tester, 'lock');
    await tester.pump(const Duration(minutes: 6));
    expect(find.text('Save your recovery key'), findsOneWidget);
    await tap(tester, find.text('I have saved it'));
    await tap(tester, find.widgetWithText(FilledButton, 'Done'));
    expect(private, findsNothing);
    await unlock(tester);
    expect(find.textContaining('That is not the passphrase'), findsOneWidget);
    await tester.enterText(field('PIN or passphrase'), 'a longer one');
    await tap(tester, find.widgetWithText(FilledButton, 'Unlock'));
    expect(private, findsOneWidget);
    await close(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('on a phone: one minute away, the screen, the back button', (tester) async {
    device.isMobile = true;
    make();
    await start(tester, size: const Size(400, 800));
    final private = find.text('Private');
    void go(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);
    const away = [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused];
    const back = [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed];
    await unlock(tester);
    go(away);
    await tester.pump(const Duration(seconds: 50));
    go(back);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 50));
    expect(private, findsOneWidget);
    go(away);
    await tester.pump(const Duration(seconds: 61));
    go(back);
    await tester.pumpAndSettle();
    expect(private, findsNothing);
    await unlock(tester);
    await say(tester, 'screenOff');
    expect(private, findsNothing);
    await unlock(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(private, findsNothing);
    expect(find.text('Zanzibar'), findsWidgets);
    await close(tester);
  });

  testWidgets('the fingerprint has a key of its own', (tester) async {
    device.isMobile = true;
    final asked = <String>[];
    final known = <String, int>{};
    Uint8List turned(List<Object?> of) => Uint8List.fromList(
        [for (final b in of[1]! as Uint8List) b ^ known[of[0]! as String]!]);
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('tailleaf/device'), (call) async {
      if (call.method.startsWith('fingerprint')) asked.add(call.method);
      switch (call.method) {
        case 'fingerprint':
          return true;
        case 'fingerprintKeep':
          known[(call.arguments as List)[0] as String] = 0x5A;
          return turned(call.arguments as List<Object?>);
        case 'fingerprintOpen':
          return turned(call.arguments as List<Object?>);
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('tailleaf/device'), null));
    make();
    await start(tester, size: const Size(400, 800));
    await unlock(tester);
    await tap(tester, find.byTooltip('Settings'));
    await tap(tester, find.byType(Switch));
    await tester.enterText(field('PIN, passphrase or recovery key'), pin);
    await tap(tester, find.widgetWithText(FilledButton, 'Turn on'));
    expect(known.keys.single, startsWith('private-'));
    expect(settings.fingerprintFile.existsSync(), isFalse);
    await say(tester, 'screenOff');
    asked.clear();
    await search(tester, word);
    expect(asked, contains('fingerprintOpen'));
    expect(find.text('Private'), findsOneWidget);
    await close(tester);
  });

  testWidgets('every screen looks the same with and without one', (tester) async {
    Future<List<Uint8List>> pictures() async {
      // What a search opened would open again.
      settings.lastNote = null;
      await start(tester);
      final all = <Uint8List>[];
      Future<void> take() async {
        final view = tester.binding.renderViews.single;
        await tester.runAsync(() async {
          // ignore: invalid_use_of_protected_member
          final image = await (view.layer! as OffsetLayer).toImage(Offset.zero & view.size);
          all.add((await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
              .buffer
              .asUint8List());
          image.dispose();
        });
      }

      await take();
      await search(tester, 'milk');
      await take();
      await search(tester, 'nothing like it');
      await take();
      await press(tester, LogicalKeyboardKey.keyF);
      await tap(tester, find.byTooltip(RegExp('^Settings')));
      await take();
      await tap(tester, find.text('Make a private folder'));
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await take();
      await tap(tester, find.text('Cancel'));
      await close(tester);
      return all;
    }

    final without = await pictures();
    make();
    make();
    final withTwo = await pictures();
    expect(without, hasLength(5));
    for (final (i, picture) in without.indexed) {
      expect(listEquals(picture, withTwo[i]), isTrue, reason: 'picture $i');
      expect(picture.toSet().length, greaterThan(4), reason: 'there is something on it');
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}

/// The text on the screen, and what a person types into it.
class MarkdownText {
  MarkdownText(this._editor);

  final NoteEditor _editor;

  String get text => _editor.controller.text;
  set text(String value) => _editor.controller.text = value;
}
