import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/app/app.dart';
import 'package:tailleaf/app/device.dart' as device;
import 'package:tailleaf/app/encryption.dart';
import 'package:tailleaf/app/settings.dart';
import 'package:tailleaf/editor/note_editor.dart';
import 'package:tailleaf/vault/convert.dart';
import 'package:tailleaf/vault/key_file.dart';
import 'package:tailleaf/vault/vault.dart';

import 'direct_store.dart';

/// The real work, without an isolate.
class DirectEncryption implements Encryption {
  @override
  Future<String> turnOn(Settings s, String passphrase, ShowProgress onProgress) async =>
      Converter(s.place, loadSodium()).turnOn(passphrase, onProgress: onProgress);
  @override
  Future<void> turnOff(Settings s, String secret, ShowProgress onProgress) async =>
      Converter(s.place, loadSodium()).turnOff(secret, onProgress: onProgress);
  @override
  Future<String> change(Settings s, String secret, String passphrase) async =>
      Converter(s.place, loadSodium()).change(secret, passphrase);
}

void main() {
  const passphrase = 'correct horse battery';
  late Directory temp;
  late Settings settings;
  late DirectStore store;
  KeyFile.memory = 8 << 20;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tailleaf_test');
    settings = Settings(
        data: Directory(p.join(temp.path, 'data')), defaultFolder: p.join(temp.path, 'notes'));
    Vault(Directory(settings.folder), File(settings.indexFile))
      ..put('Zanzibar.md', '# Zanzibar\n\nquokka'.codeUnits, DateTime(2026))
      ..close();
  });
  tearDown(() {
    device.isMobile = false;
    temp.deleteSync(recursive: true);
  });

  /// As the vault's isolate does it.
  DirectStore open(Settings s, String? secret) {
    final place = s.place, sodium = loadSodium();
    Converter(place, sodium).tidy();
    final file = place.readKey();
    if (file == null) return DirectStore(Vault(Directory(place.root), File(place.index)));
    if (secret == null) throw const VaultLocked();
    final keys = VaultKeys(sodium, file.unlock(sodium, secret));
    return DirectStore(
        Vault(Directory(place.root), File(VaultPlace.sealed(place.index)), keys: keys));
  }

  Future<void> start(WidgetTester tester, {Size size = const Size(1100, 900)}) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(TailleafApp(
      settings: settings,
      encryption: DirectEncryption(),
      openStore: (s, secret) async => store = open(s, secret),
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

  Future<void> unlock(WidgetTester tester, String secret) async {
    await tester.enterText(field('Passphrase'), secret);
    await tap(tester, find.widgetWithText(FilledButton, 'Unlock'));
  }

  /// Any file that shows the words of the note.
  List<String> readable() => [
        for (final f in temp.listSync(recursive: true).whereType<File>())
          if ('${f.path} ${String.fromCharCodes(f.readAsBytesSync())}'
              .toLowerCase()
              .contains(RegExp('zanzibar|quokka')))
            f.path,
      ];

  testWidgets('turning on, the recovery key, and turning off again', (tester) async {
    await start(tester);
    await tap(tester, find.text('Zanzibar').first);
    expect(find.byType(NoteEditor), findsOneWidget);
    expect(find.byTooltip('Lock (Ctrl+L)'), findsNothing);
    await press(tester, LogicalKeyboardKey.comma);
    await tap(tester, find.text('Encrypt notes'));

    final button = find.widgetWithText(FilledButton, 'Encrypt notes');
    await tester.enterText(field('Passphrase'), 'short');
    await tester.enterText(field('Repeat the passphrase'), 'short');
    await tap(tester, button);
    expect(find.text('The passphrase needs at least 8 characters.'), findsOneWidget);
    await tester.enterText(field('Passphrase'), passphrase);
    await tap(tester, button);
    expect(find.text('The two passphrases are not the same.'), findsOneWidget);
    expect(store.isSealed, isFalse);
    await tester.enterText(field('Repeat the passphrase'), passphrase);
    await tap(tester, button);

    // It does not go away before the owner says that it is saved.
    expect(find.text('Save your recovery key'), findsOneWidget);
    final recovery = tester.widget<SelectableText>(find.byType(SelectableText)).data!;
    expect(recovery, matches(RegExp(r'^([0-9A-Z]{4}-){7}[0-9A-Z]{4}$')));
    final done = find.widgetWithText(FilledButton, 'Done');
    expect(tester.widget<FilledButton>(done).enabled, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.binding.handlePopRoute();
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'tailleaf/device', const StandardMethodCodec().encodeMethodCall(const MethodCall('lock')), (_) {});
    await tester.pumpAndSettle();
    expect(find.text(recovery), findsOneWidget);
    await tap(tester, find.text('I have saved it'));
    await tap(tester, done);
    expect(store.isSealed, isTrue);
    expect(find.text('Zanzibar'), findsWidgets);
    expect(readable(), isEmpty);
    await tap(tester, find.text('Zanzibar').first);
    await tester.pump(const Duration(seconds: 1));
    expect(readable(), isEmpty, reason: 'also not as the last note in the settings');

    // Back to readable files, with the recovery key.
    await press(tester, LogicalKeyboardKey.comma);
    await tap(tester, find.text('Turn off'));
    await tester.enterText(field('Passphrase or recovery key'), 'wrong wrong');
    await tap(tester, find.widgetWithText(FilledButton, 'Turn off encryption'));
    expect(find.textContaining('That is not the passphrase'), findsOneWidget);
    await tester.enterText(field('Passphrase or recovery key'), recovery);
    await tap(tester, find.widgetWithText(FilledButton, 'Turn off encryption'));
    expect(find.byType(Dialog), findsNothing);
    expect(store.isSealed, isFalse);
    expect(File(p.join(settings.folder, 'Zanzibar.md')).readAsStringSync(), '# Zanzibar\n\nquokka');
    await close(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('locking saves first, shows nothing, and opens the same note again', (tester) async {
    Converter(settings.place, loadSodium()).turnOn(passphrase);
    await start(tester);
    expect(find.text('Your notes are locked'), findsOneWidget);
    expect(find.text('Zanzibar'), findsNothing);
    await unlock(tester, 'not the passphrase');
    expect(find.textContaining('That is not the passphrase'), findsOneWidget);
    await unlock(tester, passphrase);
    await tap(tester, find.text('Zanzibar').first);

    tester.widget<NoteEditor>(find.byType(NoteEditor)).controller.text = '# Zanzibar\n\ntyped just now';
    await press(tester, LogicalKeyboardKey.keyL);
    expect(find.text('Your notes are locked'), findsOneWidget);
    expect(find.byType(NoteEditor), findsNothing);
    expect(store.vault.root.listSync(recursive: true).where((f) => f.path.endsWith('.md')), isEmpty);
    await unlock(tester, passphrase);
    expect(tester.widget<NoteEditor>(find.byType(NoteEditor)).controller.text,
        '# Zanzibar\n\ntyped just now');

    // What cannot be saved is not thrown away.
    store.broken = true;
    tester.widget<NoteEditor>(find.byType(NoteEditor)).controller.text = '# Zanzibar\n\nnot saved';
    await tap(tester, find.byTooltip('Lock (Ctrl+L)'));
    expect(find.text('Your notes are locked'), findsNothing);
    expect(tester.widget<NoteEditor>(find.byType(NoteEditor)).controller.text, contains('not saved'));
    store.broken = false;
    await tap(tester, find.byTooltip('Lock (Ctrl+L)'));
    expect(find.text('Your notes are locked'), findsOneWidget);
    await close(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('a phone locks after five minutes away, not before', (tester) async {
    device.isMobile = true;
    Converter(settings.place, loadSodium()).turnOn(passphrase);
    await start(tester, size: const Size(400, 800));
    await unlock(tester, passphrase);
    expect(find.text('Zanzibar'), findsWidgets);
    void go(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);
    const away = [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused];
    const back = [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed];
    go(away);
    await tester.pump(const Duration(minutes: 4));
    go(back);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 4));
    expect(find.text('Zanzibar'), findsWidgets);
    go(away);
    await tester.pump(const Duration(minutes: 5, seconds: 1));
    go(back);
    await tester.pumpAndSettle();
    expect(find.text('Your notes are locked'), findsOneWidget);
    await close(tester);
  });
}
