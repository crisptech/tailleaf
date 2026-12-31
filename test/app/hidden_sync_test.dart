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
  KeyFile.memory = 8 << 20;

  setUp(() {
    device.isMobile = true;
    planned = [];
    listening = false;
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
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    // The next test starts in front again.
    addTearDown(() => go(tester, back));
    if (hidden) go(tester, away);
    await tester.pumpWidget(TailleafApp(
      settings: settings,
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

  testWidgets('a computer has no such switch', (tester) async {
    device.isMobile = false;
    await start(tester, hidden: false);
    await tester.tap(find.byTooltip('Settings (Ctrl+,)').evaluate().isEmpty
        ? find.byTooltip('Settings')
        : find.byTooltip('Settings (Ctrl+,)'));
    await tester.pumpAndSettle();
    expect(find.text('Sync while closed'), findsNothing);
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
