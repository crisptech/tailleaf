import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/app/app.dart';
import 'package:tailleaf/app/device.dart' as device;
import 'package:tailleaf/app/encryption.dart';
import 'package:tailleaf/app/fingerprint.dart';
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
  @override
  Future<KeptKey> key(Settings s, String secret) async =>
      s.place.readKey()!.keep(loadSodium(), secret);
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
  DirectStore open(Settings s, String? secret, KeptKey? key) {
    final place = s.place, sodium = loadSodium();
    Converter(place, sodium).tidy();
    final file = place.readKey();
    if (file == null) return DirectStore(Vault(Directory(place.root), File(place.index)));
    if (secret == null && key == null) throw const VaultLocked();
    final keys = VaultKeys(
        sodium, key == null ? file.unlock(sodium, secret!) : file.unlockKept(sodium, key));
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
      openStore: (s, secret, key) async => store = open(s, secret, key),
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
    await tester.enterText(field('Passphrase'), 'not the passphrase');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.textContaining('That is not the passphrase'), findsOneWidget);
    final typed = tester.widget<EditableText>(find.byType(EditableText));
    expect(typed.focusNode.hasFocus, isTrue);
    expect(typed.controller.selection, const TextSelection(baseOffset: 0, extentOffset: 18),
        reason: 'the next key starts anew');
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

  group('a fingerprint', () {
    const channel = 'tailleaf/device';

    /// What the phone does with the next finger: a word is an error.
    late String finger;
    late bool known;
    late int questions;
    Uint8List? phoneKey;

    setUp(() {
      device.isMobile = true;
      finger = 'right';
      known = true;
      questions = 0;
      phoneKey = null;
      Converter(settings.place, loadSodium()).turnOn(passphrase);
      Future<Object?> answer(MethodCall call) async {
        Uint8List turned(Object? sent) {
          final [name as String, bytes as Uint8List] = sent! as List<Object?>;
          expect(name, 'notes');
          return Uint8List.fromList([for (final b in bytes) b ^ phoneKey![0]]);
        }

        void ask() {
          questions++;
          // The question covers the app, which is in front again only after the answer.
          final binding = WidgetsBinding.instance;
          binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          Timer(const Duration(milliseconds: 50),
              () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
          if (finger != 'right') throw PlatformException(code: finger);
        }

        switch (call.method) {
          case 'fingerprint':
            return known;
          case 'fingerprintKeep':
            ask();
            phoneKey = Uint8List.fromList([0x5A + questions]);
            return turned(call.arguments);
          case 'fingerprintOpen':
            if (phoneKey == null) throw PlatformException(code: 'gone');
            ask();
            return turned(call.arguments);
          case 'fingerprintForget':
            phoneKey = null;
        }
        return null;
      }

      // Not the mock for methods: as on a phone, what comes back cannot be written to.
      const codec = StandardMethodCodec();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler(channel, (message) async {
        ByteData sent;
        try {
          sent = codec.encodeSuccessEnvelope(await answer(codec.decodeMethodCall(message)));
        } on PlatformException catch (e) {
          sent = codec.encodeErrorEnvelope(code: e.code);
        }
        return sent.asUnmodifiableView();
      });
    });
    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(channel, null));

    const phone = Size(400, 1400);
    final locked = find.text('Your notes are locked');
    final use = find.text('Use fingerprint');

    Future<void> openSettings(WidgetTester tester) =>
        tap(tester, find.byTooltip('Settings'));

    Future<void> turnOn(WidgetTester tester) async {
      await openSettings(tester);
      await tap(tester, find.byType(Switch).first);
      await tester.enterText(field('Passphrase or recovery key'), passphrase);
      await tap(tester, find.widgetWithText(FilledButton, 'Turn on'));
    }

    /// Ends the app and starts it again.
    Future<void> again(WidgetTester tester) async {
      await close(tester);
      await start(tester, size: phone);
    }

    void typedAgo(Duration ago) {
      final file = settings.fingerprintFile;
      final values = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      values['typed'] = DateTime.now().subtract(ago).millisecondsSinceEpoch;
      file.writeAsStringSync(jsonEncode(values));
    }

    testWidgets('opens the notes by itself, but not after locking by hand', (tester) async {
      await start(tester, size: phone);
      expect(use, findsNothing);
      expect(questions, 0);
      await unlock(tester, passphrase);
      final key = settings.place.readKey()!.keep(loadSodium(), passphrase);
      await turnOn(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(questions, 1);
      final saved = settings.fingerprintFile.readAsStringSync();
      for (final secret in [passphrase, base64Encode(key.bytes)]) {
        expect(saved, isNot(contains(secret)));
      }

      await again(tester);
      expect(questions, 2);
      expect(locked, findsNothing);
      expect(find.text('Zanzibar'), findsWidgets);

      await openSettings(tester);
      await tap(tester, find.text('Lock now'));
      expect(locked, findsOneWidget);
      expect(questions, 2);
      await tap(tester, use);
      expect(find.text('Zanzibar'), findsWidgets);

      // Switched off, nothing of it is left.
      await openSettings(tester);
      await tap(tester, find.byType(Switch).first);
      expect(settings.fingerprintFile.existsSync(), isFalse);
      expect(phoneKey, isNull);
      await tap(tester, find.byTooltip('Back'));
      await again(tester);
      expect(locked, findsOneWidget);
      expect(use, findsNothing);
      expect(questions, 3);
      await close(tester);
    });

    testWidgets('that does not work leaves the passphrase', (tester) async {
      await start(tester, size: phone);
      await unlock(tester, passphrase);
      await turnOn(tester);
      for (final (what, says) in [
        ('cancelled', null),
        ('blocked', 'Android has blocked the fingerprint for now'),
        ('failed', 'Try it again'),
        ('gone', 'have changed'),
      ]) {
        finger = what;
        await again(tester);
        expect(locked, findsOneWidget, reason: what);
        if (says != null) expect(find.textContaining(says), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
        expect(tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus, isTrue,
            reason: 'typing goes into the field');
        if (what == 'gone') {
          expect(settings.fingerprintFile.existsSync(), isFalse);
          expect(use, findsNothing);
        } else {
          expect(use, findsOneWidget);
        }
        await unlock(tester, passphrase);
        expect(find.text('Zanzibar'), findsWidgets, reason: what);
      }
      await close(tester);
    });

    testWidgets('needs the passphrase every two weeks', (tester) async {
      await start(tester, size: phone);
      await unlock(tester, passphrase);
      await turnOn(tester);
      typedAgo(const Duration(days: 13));
      await again(tester);
      expect(locked, findsNothing);
      for (final ago in const [Duration(days: 15), Duration(days: -3)]) {
        typedAgo(ago);
        await again(tester);
        expect(locked, findsOneWidget);
        expect(use, findsNothing);
        final back = ago.isNegative;
        expect(find.textContaining('two weeks'), back ? findsNothing : findsOneWidget);
        expect(find.textContaining('was set back'), back ? findsOneWidget : findsNothing);
        await unlock(tester, passphrase);
        await again(tester);
        expect(locked, findsNothing, reason: 'typed once, it works again');
      }

      // The two weeks can end while the lock screen is there.
      await openSettings(tester);
      await tap(tester, find.text('Lock now'));
      typedAgo(const Duration(days: 15));
      final before = questions;
      await tap(tester, use);
      expect(questions, before);
      expect(use, findsNothing);
      expect(find.textContaining('two weeks'), findsOneWidget);
      await close(tester);
    });

    testWidgets('still opens them after a new passphrase, not after a new key', (tester) async {
      const next = 'another long phrase';
      await start(tester, size: phone);
      await unlock(tester, passphrase);
      await turnOn(tester);
      await openSettings(tester);
      await tap(tester, find.text('Change passphrase'));
      await tester.enterText(field('Passphrase or recovery key'), passphrase);
      await tester.enterText(field('New passphrase'), next);
      await tester.enterText(field('Repeat the passphrase'), next);
      await tap(tester, find.widgetWithText(FilledButton, 'Change passphrase'));
      await tap(tester, find.text('I have saved it'));
      await tap(tester, find.widgetWithText(FilledButton, 'Done'));
      await again(tester);
      expect(locked, findsNothing);
      await close(tester);

      // Behind the back of the app: other notes, another key.
      Converter(settings.place, loadSodium())
        ..turnOff(next)
        ..turnOn(passphrase);
      await start(tester, size: phone);
      expect(locked, findsOneWidget);
      expect(find.textContaining('no longer opens these notes'), findsOneWidget);
      expect(settings.fingerprintFile.existsSync(), isFalse);
      await unlock(tester, passphrase);
      expect(find.text('Zanzibar'), findsWidgets);
      await close(tester);
    });

    testWidgets('comes back with the app, and goes with the encryption', (tester) async {
      await start(tester, size: phone);
      await unlock(tester, passphrase);
      await turnOn(tester);
      void go(List<AppLifecycleState> states) =>
          states.forEach(tester.binding.handleAppLifecycleStateChanged);
      go(const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
      await tester.pump(const Duration(minutes: 5, seconds: 1));
      await tester.pumpAndSettle();
      expect(questions, 1, reason: 'nobody is asked while the app is away');
      go(const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
      await tester.pumpAndSettle();
      expect(questions, 2);
      expect(find.text('Zanzibar'), findsWidgets);

      // Android starts the app to sync: there is no screen for a question.
      await close(tester);
      go(const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
      await start(tester, size: phone);
      await tester.pump(const Duration(seconds: 5));
      expect(questions, 2);
      go(const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
      await tester.pumpAndSettle();
      expect(questions, 3);
      expect(find.text('Zanzibar'), findsWidgets);

      await openSettings(tester);
      await tap(tester, find.text('Turn off'));
      await tester.enterText(field('Passphrase or recovery key'), passphrase);
      await tap(tester, find.widgetWithText(FilledButton, 'Turn off encryption'));
      expect(store.isSealed, isFalse);
      expect(settings.fingerprintFile.existsSync(), isFalse);
      expect(phoneKey, isNull);
      await close(tester);
    });

    testWidgets('is not offered without one on the phone', (tester) async {
      known = false;
      await start(tester, size: phone);
      await unlock(tester, passphrase);
      await openSettings(tester);
      expect(find.text('Lock now'), findsOneWidget);
      expect(find.text('Unlock with fingerprint'), findsNothing);
      expect(Fingerprint(() => settings.fingerprintFile).isOn, isFalse);
      await close(tester);
    });
  });
}
