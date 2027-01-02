import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/app/app.dart';
import 'package:tailleaf/app/device.dart' as device;
import 'package:tailleaf/app/settings.dart';
import 'package:tailleaf/sync/sync_state.dart';
import 'package:tailleaf/vault/convert.dart';
import 'package:tailleaf/vault/key_file.dart';
import 'package:tailleaf/vault/vault.dart';

import 'direct_store.dart';
import 'encryption_test.dart' show DirectEncryption;
import 'sync_dialog_test.dart' show FakeSync, phone;

/// A phone that syncs while nobody uses the app.
void main() {
  const passphrase = 'correct horse battery';
  const channel = MethodChannel('tailleaf/device');
  const away = [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused];
  const back = [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed];
  late Directory temp;
  late Settings settings;
  late FakeSync sync;

  /// What the app told Android: whether to start it now and then.
  late List<Object?> planned;
  late bool listening;

  /// What it told Android about staying connected, and whether Android allows that.
  late List<String> stay;
  late bool allowed;
  KeyFile.memory = 8 << 20;

  setUp(() {
    device.isMobile = true;
    planned = [];
    listening = false;
    stay = [];
    allowed = true;
    sync = FakeSync()..state = const SyncState(devices: [phone]);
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

  void go(WidgetTester tester, List<AppLifecycleState> states) =>
      states.forEach(tester.binding.handleAppLifecycleStateChanged);

  Future<void> start(WidgetTester tester, {required bool hidden}) async {
    tester.view
      ..physicalSize = const Size(400, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'syncWhileClosed') planned.add(call.arguments);
      if (call.method == 'listening') listening = true;
      if (call.method.startsWith('stay')) {
        if (call.method != 'stayIsFree') stay.add('${call.method} ${call.arguments}');
        if (call.method == 'stay') return allowed && call.arguments == true;
        if (call.method == 'stayIsFree') return false;
      }
      if (call.method == 'fingerprintOpen') return Uint8List(32).asUnmodifiableView();
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    // The next test starts in front again.
    addTearDown(() => go(tester, back));
    if (hidden) go(tester, away);
    await tester.pumpWidget(TailleafApp(
      settings: settings,
      encryption: DirectEncryption(),
      openStore: (s, secret, key) async {
        final file = s.place.readKey();
        if (file == null) {
          return DirectStore(Vault(Directory(s.folder), File(s.indexFile)))..sync = sync;
        }
        if (secret == null) throw const VaultLocked();
        final sodium = loadSodium();
        return DirectStore(Vault(Directory(s.folder), File(VaultPlace.sealed(s.indexFile)),
            keys: VaultKeys(sodium, file.unlock(sodium, secret))))
          ..sync = sync;
      },
    ));
    await tester.pumpAndSettle();
  }

  /// Android starts a run. True if the app answered that it is over.
  Future<bool> run(WidgetTester tester, [String method = 'sync']) async {
    var answered = false;
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(channel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall(method)), (_) => answered = true);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    return answered;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }

  testWidgets('started without a screen it syncs once, and opens as usual later', (tester) async {
    await start(tester, hidden: true);
    expect(listening, isTrue);
    expect(planned, [true]);
    expect(await run(tester), isTrue);
    expect(sync.calls, ['once']);
    await run(tester, 'stopSync');
    expect(sync.calls, ['once', 'stop once']);
    go(tester, back);
    await tester.pumpAndSettle();
    expect(sync.calls.last, 'wake');
    expect(find.text('Zanzibar'), findsWidgets);
    sync.calls.clear();
    expect(await run(tester), isTrue);
    expect(sync.calls, isEmpty, reason: 'the open app syncs anyway');
    go(tester, away);
    await tester.pump(const Duration(seconds: 1));
    expect(sync.calls, ['sleep']);
    await run(tester);
    expect(sync.calls, ['sleep', 'once']);
    await close(tester);
  });

  testWidgets('the switch and paired devices decide whether Android starts it', (tester) async {
    sync.state = const SyncState();
    await start(tester, hidden: false);
    expect(planned, [false]);
    sync.put(const SyncState(devices: [phone]));
    await tester.pump();
    expect(planned, [false, true]);
    sync.put(const SyncState(devices: [phone]));
    await tester.pump();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    final row = find.ancestor(
        of: find.text('Sync while closed'), matching: find.byType(MergeSemantics));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: row, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(planned, [false, true, false]);
    expect(Settings(data: settings.data, defaultFolder: settings.folder).syncClosed, isFalse);
    go(tester, away);
    await tester.pump(const Duration(seconds: 1));
    sync.calls.clear();
    expect(await run(tester), isTrue);
    expect(sync.calls, isEmpty);
    await close(tester);
  });

  const pc = DeviceState(id: 'pc', name: 'Desk', mobile: false, connected: false, left: 0);
  const connected = DeviceState(id: 'pc', name: 'Desk', mobile: false, connected: true, left: 0);

  Future<void> tapStay(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    final row =
        find.ancestor(of: find.text('Stay connected'), matching: find.byType(MergeSemantics));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: row, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
  }

  testWidgets('stays connected only if the owner wants it, to a computer', (tester) async {
    sync.state = const SyncState(devices: [phone, pc]);
    await start(tester, hidden: false);
    expect(stay, ['stay false'], reason: 'off until someone turns it on');
    go(tester, away);
    await tester.pump(const Duration(seconds: 1));
    expect(sync.calls.last, 'sleep');
    go(tester, back);
    await tester.pumpAndSettle();
    stay.clear();

    await tapStay(tester);
    expect(stay, containsAllInOrder(['stay true', 'stayAsk null']));
    expect(find.text('Allow it in the background'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    sync.put(const SyncState(devices: [phone, connected]));
    await tester.pump();
    expect(stay.last, 'stayShows true');
    sync.calls.clear();
    go(tester, away);
    await tester.pump(const Duration(seconds: 1));
    expect(sync.calls, ['rest']);

    // What sync says decides what the notification says and whether the phone may sleep.
    stay.clear();
    sync.put(const SyncState(devices: [phone, pc], busy: true));
    await tester.pump();
    sync.put(const SyncState(devices: [phone, pc]));
    await tester.pump();
    sync.put(const SyncState(devices: [phone, connected]));
    await tester.pump();
    sync.put(const SyncState(devices: [phone, connected]));
    await tester.pump();
    expect(stay, ['stayAwake true', 'stayAwake false', 'stayShows false', 'stayShows true']);

    await run(tester, 'network');
    await run(tester);
    expect(sync.calls, ['rest', 'network', 'once']);

    // The button in the notification.
    stay.clear();
    await run(tester, 'stayOff');
    expect(stay, ['stay false']);
    expect(sync.calls.last, 'sleep');
    expect(Settings(data: settings.data, defaultFolder: settings.folder).stayConnected, isFalse);
    await close(tester);
  });

  testWidgets('says what is missing, and needs "Sync while closed"', (tester) async {
    await start(tester, hidden: false);
    await tapStay(tester);
    expect(stay, ['stay false', 'stayAsk null'], reason: 'only phones are paired');
    expect(find.text('Pair this phone with a computer first.'), findsOneWidget);
    sync.put(const SyncState(devices: [
      DeviceState(id: 'pc', name: 'Desk', mobile: false, connected: true, left: 0, outdated: true),
    ]));
    await tester.pumpAndSettle();
    expect(find.textContaining('Desk needs the new version'), findsOneWidget);
    expect(stay, hasLength(2));
    sync.put(const SyncState(devices: [connected]));
    await tester.pumpAndSettle();
    expect(stay, contains('stay true'));
    expect(sync.staying, isTrue, reason: 'the computer has to know before the app is left');
    settings.syncClosed = false;
    await tester.pumpAndSettle();
    expect(stay.last, 'stay false');
    expect(sync.staying, isFalse);
    await close(tester);
  });

  testWidgets('if Android does not allow it, it sleeps as before and asks again', (tester) async {
    settings.stayConnected = true;
    allowed = false;
    sync.state = const SyncState(devices: [pc]);
    await start(tester, hidden: true);
    expect(stay, ['stay true']);
    await run(tester);
    expect(sync.calls, ['once']);
    expect(stay, ['stay true', 'stay true']);
    expect(sync.staying, isFalse);
    allowed = true;
    go(tester, back);
    await tester.pumpAndSettle();
    go(tester, away);
    await tester.pump(const Duration(seconds: 1));
    expect(sync.calls.last, 'rest');
    expect(sync.staying, isTrue);
    await close(tester);
  });

  testWidgets('started after a restart of the phone it connects without a screen', (tester) async {
    settings.stayConnected = true;
    sync.state = const SyncState(devices: [pc]);
    await start(tester, hidden: true);
    expect(stay.first, 'stay true');
    expect(sync.calls, ['rest']);
    await close(tester);
  });

  Future<void> unlock(WidgetTester tester, String secret) async {
    await tester.enterText(find.widgetWithText(TextField, 'Passphrase'), secret);
    await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
    await tester.pumpAndSettle();
  }

  testWidgets('encrypted notes: the screen is locked and sync goes on', (tester) async {
    Converter(settings.place, loadSodium()).turnOn(passphrase);
    settings.stayConnected = true;
    sync.state = const SyncState(devices: [connected]);
    await start(tester, hidden: false);
    expect(stay, ['stay false'], reason: 'nobody can read them yet');
    await unlock(tester, passphrase);
    expect(stay, contains('stay true'));
    expect(sync.staying, isTrue);
    expect(find.text('Zanzibar'), findsWidgets);

    go(tester, away);
    await tester.pump(const Duration(minutes: 4));
    go(tester, back);
    await tester.pumpAndSettle();
    expect(find.text('Zanzibar'), findsWidgets, reason: 'not locked yet');
    sync.calls.clear();
    stay.clear();

    final semantics = tester.ensureSemantics();
    for (final drawn in [true, false]) {
      go(tester, away);
      // Android may hold the timers of an app that sleeps, so it also looks at the clock.
      await tester.pump(Duration(minutes: 5, seconds: drawn ? 1 : 0));
      await run(tester);
      expect(sync.calls, contains('once'), reason: 'it still syncs');
      expect(stay, isEmpty);
      go(tester, back);
      await tester.pump();
      expect(find.text('Your notes are locked'), findsOneWidget);
      expect(find.textContaining('anzibar', skipOffstage: false), findsNothing);
      expect(find.textContaining('quokka', findRichText: true, skipOffstage: false), findsNothing);
      expect(find.bySemanticsLabel(RegExp('anzibar|quokka')), findsNothing);
      await unlock(tester, 'something else');
      expect(find.text('Your notes are locked'), findsOneWidget);
      expect(find.textContaining('anzibar', skipOffstage: false), findsNothing);
      await unlock(tester, passphrase);
      expect(find.text('Zanzibar'), findsWidgets);
    }
    semantics.dispose();

    // Turned off in the notification while the screen is locked: nothing needs the key.
    go(tester, away);
    await tester.pump(const Duration(minutes: 6));
    await run(tester, 'stayOff');
    await tester.pumpAndSettle();
    expect(planned.last, isFalse);
    expect(stay.last, 'stay false');
    sync.calls.clear();
    await run(tester);
    expect(sync.calls, isEmpty);
    go(tester, back);
    await tester.pumpAndSettle();
    expect(find.text('Your notes are locked'), findsOneWidget);
    await unlock(tester, passphrase);
    expect(find.text('Zanzibar'), findsWidgets);
    await close(tester);
  });

  testWidgets('a fingerprint shows them again, but not one kept for other notes', (tester) async {
    Converter(settings.place, loadSodium()).turnOn(passphrase);
    void keep(String file) {
      settings.fingerprintFile.parent.createSync(recursive: true);
      settings.fingerprintFile.writeAsStringSync(jsonEncode({
        'kept': base64Encode([1, 2, 3]),
        'file': file,
        'typed': DateTime.now().millisecondsSinceEpoch,
      }));
    }

    settings.stayConnected = true;
    sync.state = const SyncState(devices: [connected]);
    await start(tester, hidden: false);
    await unlock(tester, passphrase);
    keep(settings.place.readKey()!.id);
    go(tester, away);
    await tester.pump(const Duration(minutes: 6));
    go(tester, back);
    await tester.pumpAndSettle();
    expect(find.text('Zanzibar'), findsWidgets);

    go(tester, away);
    await tester.pump(const Duration(minutes: 6));
    keep('of other notes');
    go(tester, back);
    await tester.pumpAndSettle();
    expect(find.text('Your notes are locked'), findsOneWidget);
    expect(find.textContaining('The fingerprint no longer opens these notes'), findsOneWidget);
    await close(tester);
  });

  testWidgets('"Lock now" ends the connection too', (tester) async {
    Converter(settings.place, loadSodium()).turnOn(passphrase);
    settings.stayConnected = true;
    sync.state = const SyncState(devices: [connected]);
    await start(tester, hidden: false);
    await unlock(tester, passphrase);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Lock now'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lock now'));
    await tester.pumpAndSettle();
    expect(find.text('Your notes are locked'), findsOneWidget);
    expect(stay.last, 'stay false');
    expect(planned.last, isFalse);
    sync.calls.clear();
    go(tester, away);
    await tester.pump(const Duration(seconds: 1));
    await run(tester);
    expect(sync.calls, isEmpty);
    await close(tester);
  });

  testWidgets('a computer has no such switch', (tester) async {
    device.isMobile = false;
    await start(tester, hidden: false);
    await tester.tap(find.byTooltip('Settings (Ctrl+,)').evaluate().isEmpty
        ? find.byTooltip('Settings')
        : find.byTooltip('Settings (Ctrl+,)'));
    await tester.pumpAndSettle();
    expect(find.text('Sync while closed'), findsNothing);
    expect(find.text('Stay connected'), findsNothing);
    expect(planned, isEmpty);
    await close(tester);
  });

  testWidgets('locked notes stay locked and leave the phone alone', (tester) async {
    Converter(settings.place, loadSodium()).turnOn(passphrase);
    await start(tester, hidden: true);
    expect(planned, [false]);
    expect(await run(tester), isTrue);
    expect(sync.calls, isEmpty);
    go(tester, back);
    await tester.pumpAndSettle();
    expect(find.text('Your notes are locked'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Passphrase'), passphrase);
    await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
    await tester.pumpAndSettle();
    expect(planned, [false, true]);
    go(tester, away);
    await tester.pump(const Duration(minutes: 4));
    await run(tester);
    expect(sync.calls.last, 'once', reason: 'not locked yet');
    sync.calls.clear();
    // Longer than the lock takes.
    await tester.pump(const Duration(minutes: 2));
    await tester.pump(const Duration(seconds: 1));
    expect(await run(tester), isTrue);
    expect(sync.calls, isEmpty);
    expect(planned, [false, true, false]);
    await close(tester);
  });
}
