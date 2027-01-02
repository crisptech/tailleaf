import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tailleaf/app/device.dart';
import 'package:tailleaf/app/share_dialog.dart';
import 'package:tailleaf/design/theme.dart';
import 'package:tailleaf/share/sharing.dart';
import 'package:tailleaf/sync/sync_state.dart';
import 'package:tailleaf/vault/vault.dart';

import 'sync_dialog_test.dart' show FakeSync;

/// A computer that remembers people.
class SharingSync extends FakeSync {
  final people = <Person>[];
  String? fails;
  List<({String address, bool isLocal})> links = const [
    (address: 'http://192.168.178.21:47880', isLocal: true),
    (address: 'http://100.101.102.103:47880', isLocal: false),
  ];

  @override
  Future<Sharing> share(ShareStep step, {String? person, String? name, String? path}) async {
    if (fails case final text?) throw VaultException(text);
    final at = people.indexWhere((p) => p.id == person);
    Person change(Person p, {List<({String id, String title})>? notes, String? code}) => Person(
        id: p.id, name: p.name, notes: notes ?? p.notes, code: code ?? p.code, seen: p.seen,
        browsers: p.browsers);
    const note = (id: 'n1', title: 'Plan');
    switch (step) {
      case ShareStep.look:
      case ShareStep.add when name!.trim().isEmpty:
        if (step == ShareStep.add) throw const VaultException('Type a name first.');
      case ShareStep.add:
        people.add(Person(
            id: 'p${people.length}', name: name!, notes: [if (path != null) note], code: '2CAF-6J59'));
      case ShareStep.allow:
        people[at] = change(people[at], notes: [...people[at].notes, note]);
      case ShareStep.deny:
        people[at] = change(people[at], notes: []);
      case ShareStep.remove:
        people.removeAt(at);
      case ShareStep.code:
        people[at] = change(people[at], code: 'NEW1-NEW1');
    }
    return Sharing(people: [...people], links: links, note: path == null ? null : 'n1');
  }
}

void main() {
  late SharingSync sync;

  Future<void> start(WidgetTester tester, Size size, {String? path, double text = 1}) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(MaterialApp(
      theme: themeFor(Brightness.light),
      home: Scaffold(body: ShareDialog(key: UniqueKey(), sync: sync, path: path, title: 'Plan')),
    ));
    await tester.pumpAndSettle();
  }

  setUp(() => sync = SharingSync());

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.pumpAndSettle();
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  for (final (size, text) in [
    (const Size(1100, 800), 1.0), (const Size(320, 560), 1.0), (const Size(360, 640), 2.0), //
  ]) {
    testWidgets('sharing works at ${size.width.round()} pixels and text times $text', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,
          (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      await start(tester, size, path: 'Plan.md', text: text);
      await tap(tester, find.text('Share with them'));
      expect(find.text('Type a name first.'), findsOneWidget);
      await tester.ensureVisible(find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'Sam');
      await tap(tester, find.text('Share with them'));
      expect(find.text('Type a name first.'), findsNothing);
      expect(find.text('Has not opened the link yet'), findsOneWidget);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      expect(find.textContaining('Not encrypted'), findsOneWidget);
      await tap(tester, find.text('Copy').first);
      expect(copied, 'http://192.168.178.21:47880/open/2CAF-6J59');
      expect(find.text('Copied'), findsOneWidget);
      await tap(tester, find.byType(Switch));
      expect(sync.people.single.notes, isEmpty);
      expect(find.textContaining('http://'), findsNothing);
      expect(tester.takeException(), isNull);

      await start(tester, size, text: text);
      expect(find.text('Reads no note now'), findsOneWidget);
      await tap(tester, find.text('Remove'));
      await tap(tester, find.text('Remove').last);
      expect(sync.people, isEmpty);
      expect(find.text('Who is it for?'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('without a network it says what to do', (tester) async {
    sync.links = const [];
    sync.put(const SyncState(
        network: false, local: LocalState(name: 'Home', isPrivate: true, allowed: false)));
    await start(tester, const Size(400, 700), path: 'Plan.md');
    expect(find.textContaining('Nobody can reach this computer yet'), findsOneWidget);
    sync.links = const [(address: 'http://192.168.178.21:47880', isLocal: true)];
    await tap(tester, find.byType(Switch));
    expect(sync.calls, contains('use true'));
    expect(find.textContaining('Nobody can reach'), findsNothing);
  });

  testWidgets('a phone does not offer its own network for the page', (tester) async {
    isMobile = true;
    addTearDown(() => isMobile = false);
    sync.links = const [];
    sync.put(const SyncState(local: LocalState(name: 'Wi-Fi', isPrivate: true, allowed: true)));
    await start(tester, const Size(400, 700), path: 'Plan.md');
    expect(find.text('Reachable in this network'), findsNothing);
    expect(find.textContaining('Your computer cannot be reached now'), findsOneWidget);
  });

  testWidgets('a phone without its computer can try again', (tester) async {
    sync.fails = 'Your computer is not connected now.';
    await start(tester, const Size(400, 700), path: 'Plan.md');
    expect(find.text('Your computer is not connected now.'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    sync.fails = null;
    await tap(tester, find.text('Try again'));
    expect(find.text('Who is it for?'), findsOneWidget);
  });
}
