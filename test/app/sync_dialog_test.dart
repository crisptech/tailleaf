import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tailleaf/app/sync_dialog.dart';
import 'package:tailleaf/design/theme.dart';
import 'package:tailleaf/share/sharing.dart';
import 'package:tailleaf/sync/local_network.dart';
import 'package:tailleaf/sync/sync_state.dart';
import 'package:tailleaf/vault/note_store.dart';
import 'package:tailleaf/vault/vault.dart';

class FakeSync implements SyncControl {
  final _letters = StreamController<String>.broadcast(sync: true);
  @override
  Stream<String> get letters => _letters.stream;
  @override
  Future<void> lettersChanged() async => calls.add('letters');
  @override
  Future<bool> moveAway(MovingNote note, String letter) async => false;
  @override
  Future<void> movedAway() async {}

  @override
  Future<void> rest() async => calls.add('rest');
  @override
  Future<void> stay(bool on) async => staying = on;

  /// What the computers were told.
  bool? staying;
  @override
  Future<void> networkChanged() async => calls.add('network');
  @override
  Future<void> setNetworks(List<LocalNetwork> networks) async => this.networks = networks;
  List<LocalNetwork>? networks;
  @override
  Future<void> useNetwork(bool on) async {
    calls.add('use $on');
    final local = state!.local!;
    put(SyncState(
        network: on && local.isPrivate,
        local: LocalState(name: local.name, isPrivate: local.isPrivate, allowed: on)));
  }

  @override
  Future<Sharing> share(ShareStep step, {String? person, String? name, String? path}) async =>
      const Sharing();
  @override
  Future<void> syncOnce() async => calls.add('once');
  @override
  Future<void> stopOnce() async => calls.add('stop once');

  @override
  SyncState? state = const SyncState();
  final _states = StreamController<SyncState>.broadcast(sync: true);
  @override
  Stream<SyncState> get states => _states.stream;
  final calls = <String>[];
  String? refuse;

  void put(SyncState next) => _states.add(state = next);

  @override
  Future<void> openPairing() async => calls.add('open');
  @override
  Future<void> closePairing() async => calls.add('close');
  @override
  Future<void> showCode() async =>
      put(SyncState(code: 'ABCD-EFGH-JKMN', codeEnds: DateTime(2026, 1, 1, 14, 30)));
  @override
  Future<void> hideCode() async => put(const SyncState());
  @override
  Future<String> enterCode(String code) async {
    calls.add(code);
    if (refuse != null) throw VaultException(refuse!);
    if (slow != null) return slow!.future;
    put(const SyncState(devices: [phone]));
    return 'Phone';
  }

  /// Holds the answer back, like a device that is not there.
  Completer<String>? slow;
  @override
  Future<void> cancelEntering() async {
    calls.add('cancel');
    slow!.completeError(const VaultException('Pairing was cancelled.'));
  }

  @override
  Future<void> removeDevice(String id) async {
    calls.add('remove $id');
    put(const SyncState());
  }

  @override
  Future<String> fetchUpdate() async {
    calls.add('fetch');
    if (refuse != null) throw VaultException(refuse!);
    return 'new.exe';
  }

  @override
  Future<void> setUpdateFolder(String? folder) async => calls.add('folder $folder');
  @override
  Future<void> setUpdateWeb(String? web) async => calls.add('web $web');
  /// What a check finds.
  SyncState? found;
  @override
  Future<void> checkForUpdate(String web) async {
    calls.add('check');
    await Future<void>.delayed(const Duration(seconds: 1));
    if (refuse != null) throw VaultException(refuse!);
    if (found != null) put(found!);
  }

  @override
  Future<void> wake() async => calls.add('wake');
  @override
  Future<void> sleep() async => calls.add('sleep');
}

const phone = DeviceState(id: 'x', name: 'Phone', mobile: true, connected: true, left: 0);

void main() {
  late FakeSync sync;

  Future<void> start(WidgetTester tester, Size size) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    sync = FakeSync();
    await tester.pumpWidget(MaterialApp(
      theme: themeFor(Brightness.light),
      home: Scaffold(body: SyncDialog(sync: sync)),
    ));
    await tester.pumpAndSettle();
  }

  for (final size in [const Size(1100, 700), const Size(320, 480)]) {
    testWidgets('pairing works at ${size.width.round()} pixels wide', (tester) async {
      await start(tester, size);
      await tester.tap(find.text('Show a code'));
      await tester.pumpAndSettle();
      expect(find.text('ABCD-EFGH-JKMN'), findsOneWidget);
      await tester.ensureVisible(find.text('Cancel code'));
      await tester.tap(find.text('Cancel code'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Enter a code'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'abcdefghjkmn99');
      expect(find.text('ABCD-EFGH-JKMN'), findsOneWidget);
      sync.refuse = 'That code is not right.';
      await tester.tap(find.text('Pair'));
      await tester.pumpAndSettle();
      expect(find.text('That code is not right.'), findsOneWidget);
      sync.refuse = null;
      await tester.tap(find.text('Pair'));
      await tester.pumpAndSettle();
      expect(sync.calls, contains('ABCD-EFGH-JKMN'));
      expect(find.text('Paired with Phone.'), findsOneWidget);
      expect(find.text('Connected, up to date'), findsOneWidget);

      await tester.ensureVisible(find.byIcon(Icons.close));
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stop syncing'));
      await tester.pumpAndSettle();
      expect(sync.calls, contains('remove x'));
      await tester.pumpWidget(const SizedBox());
      expect(sync.calls.last, 'close', reason: 'nothing stays open');
    });
  }

  testWidgets('Cancel works while a code is tried', (tester) async {
    await start(tester, const Size(400, 700));
    await tester.tap(find.text('Enter a code'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'abcdefghjkmn');
    sync.slow = Completer();
    await tester.tap(find.text('Pair'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Pairing'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(sync.calls.last, 'cancel');
    expect(find.text('Pairing was cancelled.'), findsNothing, reason: 'that is no error');
    expect(find.byType(TextField), findsNothing);

    // The next try shows its error again.
    sync
      ..slow = null
      ..refuse = 'That code is not right.';
    await tester.tap(find.text('Enter a code'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pair'));
    await tester.pumpAndSettle();
    expect(find.text('That code is not right.'), findsOneWidget);
  });

  testWidgets('says what to do without Tailscale', (tester) async {
    await start(tester, const Size(400, 700));
    sync.put(const SyncState(network: false));
    await tester.pumpAndSettle();
    expect(find.text('Tailscale is not connected'), findsOneWidget);
    expect(find.text('Show a code'), findsNothing);
  });

  testWidgets('offers the network without Tailscale', (tester) async {
    for (final size in [const Size(1100, 700), const Size(320, 480)]) {
      await tester.pumpWidget(const SizedBox());
      await start(tester, size);
      sync.put(const SyncState(
          network: false, local: LocalState(name: 'Home 5G', isPrivate: true, allowed: false)));
      await tester.pumpAndSettle();
      expect(find.textContaining('Home 5G'), findsOneWidget);
      await tester.ensureVisible(find.text('Use this network'));
      await tester.tap(find.text('Use this network'));
      await tester.pumpAndSettle();
      expect(sync.calls, contains('use true'));
      expect(find.text('Show a code'), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      await tester.ensureVisible(find.byType(Switch));
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(sync.calls, contains('use false'));
      expect(find.text('Show a code'), findsNothing);
    }
  });

  testWidgets('says why a public network cannot be used', (tester) async {
    await start(tester, const Size(400, 700));
    sync.put(const SyncState(
        network: false, local: LocalState(name: 'Cafe', isPrivate: false, allowed: true)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Windows calls this network public'), findsOneWidget);
    expect(find.text('Open the Windows settings'), findsOneWidget);
    expect(find.text('Show a code'), findsNothing);
  });

  test('one line sums it up', () {
    expect(SyncButton.summary(const SyncState()), 'Sync with another device');
    expect(SyncButton.summary(const SyncState(devices: [phone])), 'In sync with Phone');
    expect(SyncButton.summary(const SyncState(network: false, devices: [phone])),
        contains('Tailscale is not connected'));
    expect(SyncButton.words(const SyncState()), isNull);
    expect(SyncButton.words(const SyncState(devices: [phone])), 'in sync');
    const early = DeviceState(
        id: 'x', name: 'Phone', mobile: true, connected: true, left: 0, comparing: true);
    expect(SyncButton.words(const SyncState(devices: [early])), 'comparing');
    expect(SyncButton.summary(const SyncState(devices: [early])), 'Comparing notes');
    expect(SyncButton.words(const SyncState(network: false, devices: [phone])), 'Tailscale is off');
    const out = SyncState(network: false, usesLocal: true, devices: [phone]);
    expect(SyncButton.words(out), 'not in your network');
    expect(SyncButton.summary(out), contains('until this device is in your network again'));
    const away = DeviceState(id: 'x', name: 'Laptop', mobile: false, connected: false, left: 0);
    expect(SyncButton.words(const SyncState(devices: [away])), 'not connected');
    expect(SyncButton.words(const SyncState(devices: [phone, away])), 'in sync with Phone');
  });
}
