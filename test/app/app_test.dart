import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/app/app.dart';
import 'package:tailleaf/app/device.dart' as device;
import 'package:tailleaf/app/dates.dart';
import 'package:tailleaf/app/note_list.dart';
import 'package:tailleaf/app/settings.dart';
import 'package:tailleaf/app/update_bar.dart';
import 'package:tailleaf/design/theme.dart';
import 'package:tailleaf/editor/note_editor.dart';
import 'package:tailleaf/sync/sync_state.dart';
import 'package:tailleaf/update/update_state.dart';
import 'package:tailleaf/update/version.dart';
import 'package:tailleaf/vault/vault.dart';

import 'direct_store.dart';
import 'sync_dialog_test.dart' show FakeSync;

double contrast(Color a, Color b) {
  final x = a.computeLuminance() + 0.05, y = b.computeLuminance() + 0.05;
  return x > y ? x / y : y / x;
}

void main() {
  late Directory temp;
  late Directory root;
  late Settings settings;
  late DirectStore store;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('tailleaf_test');
    root = Directory(p.join(temp.path, 'notes'))..createSync();
    settings = Settings(data: Directory(p.join(temp.path, 'data')), defaultFolder: root.path);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Future<void> start(
    WidgetTester tester, {
    Size size = const Size(1100, 700),
    Future<String?> Function(String file, device.AfterInstall after)? install,
    FakeSync? sync,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(TailleafApp(
      settings: settings,
      install: install ?? (_, _) async => fail('nothing to install'),
      openStore: (_, _, _) async =>
          store = DirectStore(Vault(root, File(p.join(temp.path, 'index.db'))))..sync = sync,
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

  File at(String path) => File(p.join(root.path, path));

  test('all text has a contrast of 4.5:1 or better', () {
    for (final c in [Palette.light, Palette.dark]) {
      for (final (text, surfaces) in [
        (c.ink, [c.page, c.side, c.field, c.hover, c.selected, c.selection]),
        (c.quiet, [c.page, c.side, c.field, c.hover, c.selected]),
        (c.accent, [c.page, c.side]),
        (c.warning, [c.page, c.side]),
        (c.onAccent, [c.accent]),
        (c.page, [c.ink]),
      ]) {
        for (final surface in surfaces) {
          expect(contrast(text, surface), greaterThanOrEqualTo(4.5), reason: '$text on $surface');
        }
      }
    }
    expect(contrast(Palette.dark.accent, Palette.light.ink), greaterThanOrEqualTo(4.5));
    expect(contrast(Palette.light.accent, Palette.dark.ink), greaterThanOrEqualTo(4.5));
  });

  testWidgets('the open note keeps its colour under the mouse', (tester) async {
    at('Alpha.md').writeAsStringSync('# Alpha\n\ntext');
    at('Beta.md').writeAsStringSync('# Beta\n\ntext');
    await start(tester);
    final row = tester.getTopLeft(find.text('Beta').first) - const Offset(8, 0);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: row);
    await tester.pumpAndSettle();
    await mouse.down(row);
    await mouse.up();
    await tester.pumpAndSettle();
    final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
    final pixel = await tester.runAsync(() async {
      final image = await layer.toImage(row & const Size(1, 1));
      return (await image.toByteData())!.getUint32(0);
    });
    final p = Palette.of(tester.element(find.byType(NoteListPane)));
    expect(pixel! >> 8, p.selected.toARGB32() & 0xFFFFFF);
    await close(tester);
  });

  testWidgets('a new version is one line, says how far it is, and why it failed', (tester) async {
    final sync = FakeSync()..state = const SyncState();
    var answer = Completer<String?>();
    await tester.pumpWidget(MaterialApp(
      theme: themeFor(Brightness.light),
      home: Scaffold(body: UpdateBar(sync: sync, onUpdate: () => answer.future)),
    ));
    expect(find.byType(FilledButton), findsNothing, reason: 'nothing to say');

    sync.put(const SyncState(update: UpdateState(version: '0.3.0')));
    await tester.pump();
    expect(find.text('Version 0.3.0 is ready'), findsOneWidget);
    await tester.tap(find.text('Update'));
    sync.put(const SyncState(update: UpdateState(version: '0.3.0', done: 0.456)));
    await tester.pump();
    expect(find.text('Getting version 0.3.0, 45%'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).enabled, isFalse);
    sync.put(const SyncState(update: UpdateState(version: '0.3.0')));
    await tester.pump();
    expect(find.text('Installing version 0.3.0'), findsOneWidget);

    answer.complete('The update was not installed.');
    await tester.pump();
    await tester.pump();
    expect(find.text('The update was not installed.'), findsOneWidget);
    answer = Completer();
    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(find.text('Installing version 0.3.0'), findsOneWidget);
  });

  testWidgets('an installation that never answers can be tried again', (tester) async {
    final tries = <Completer<String?>>[];
    await start(tester, size: const Size(400, 800), install: (_, _) {
      tries.add(Completer());
      return tries.last.future;
    });
    store.sync = FakeSync()..state = const SyncState(update: UpdateState(version: '0.3.0'));
    void go(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);
    const away = [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused];
    const back = [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed];
    go([...away, ...back]);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Update'));
    await tester.pump();
    await tester.pump(const Duration(minutes: 1));
    expect(find.text('Installing version 0.3.0'), findsOneWidget, reason: 'never left');

    // The owner reads Android's question for a while, then opens the app again.
    go(away);
    await tester.pump(const Duration(minutes: 1));
    go(back);
    await tester.pump(const Duration(seconds: 19));
    expect(find.text('Installing version 0.3.0'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('The update is not installed yet.'), findsOneWidget);

    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(tries, hasLength(2));
    tries.first.complete('Too late, from the first try.');
    await tester.pump();
    expect(find.text('Installing version 0.3.0'), findsOneWidget);
    tries.last.complete('The update was not installed.');
    await tester.pump();
    await tester.pump();
    expect(find.text('The update was not installed.'), findsOneWidget);
    await close(tester);
  });

  group('a new version', () {
    late List<(String, device.AfterInstall)> installed;
    late FakeSync sync;
    const channel = MethodChannel('tailleaf/device');
    Future<void> from(WidgetTester tester, String method) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          channel.name, channel.codec.encodeMethodCall(MethodCall(method)), (_) {});
      await tester.pump();
    }

    Future<void> begin(WidgetTester tester) async {
      installed = [];
      sync = FakeSync();
      await start(tester, sync: sync, install: (file, after) async {
        installed.add((file, after));
        return null;
      });
    }

    const newer = SyncState(update: UpdateState(version: '0.9.0'));
    Future<bool> quit(WidgetTester tester) async {
      Object? answer;
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(const MethodCall('quit')),
          (data) => answer = channel.codec.decodeEnvelope(data!));
      await tester.pumpAndSettle();
      return answer! as bool;
    }

    testWidgets('is installed a while after the window was closed, and only once', (tester) async {
      await begin(tester);
      sync.put(newer);
      await tester.pump(const Duration(minutes: 5));
      expect(sync.calls, ['fetch']);
      expect(installed, isEmpty, reason: 'the window is open');
      await from(tester, 'hidden');
      await tester.pump(const Duration(seconds: 29));
      await from(tester, 'shown');
      await tester.pump(const Duration(minutes: 5));
      expect(installed, isEmpty, reason: 'it was opened again');
      await from(tester, 'hidden');
      await tester.pump(const Duration(seconds: 31));
      expect(installed, [('new.exe', device.AfterInstall.hide)]);
      expect(settings.triedUpdate, '0.9.0');
      await close(tester);

      // It did not work, and the old version starts again.
      settings = Settings(data: settings.data, defaultFolder: root.path);
      await begin(tester);
      await from(tester, 'hidden');
      sync.put(newer);
      await tester.pump(const Duration(hours: 1));
      expect([...sync.calls, ...installed], isEmpty);
      expect(find.text('Version 0.9.0 is ready'), findsOneWidget, reason: 'by hand it still goes');
      sync.put(const SyncState(update: UpdateState(version: '0.9.1')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 31));
      expect(installed, hasLength(1), reason: 'the next version is tried');
      await close(tester);
    });

    testWidgets('is installed when the app quits, with the note saved', (tester) async {
      await begin(tester);
      sync.put(newer);
      await tester.pumpAndSettle();
      await press(tester, LogicalKeyboardKey.keyN);
      tester.testTextInput.enterText('# Last words');
      await tester.pump();
      expect(await quit(tester), isTrue);
      expect(installed, [('new.exe', device.AfterInstall.stayClosed)]);
      expect(at('Last words.md').existsSync(), isTrue);
      await quit(tester);
      expect(installed, hasLength(1));
      await close(tester);
    });

    testWidgets('is left alone while another installer replaces the app', (tester) async {
      await begin(tester);
      sync.put(newer);
      await tester.pumpAndSettle();
      await from(tester, 'replaced');
      await quit(tester);
      expect(installed, isEmpty);
      await close(tester);
    });

    testWidgets('waits for the button if the owner wants that', (tester) async {
      settings.autoUpdate = false;
      await begin(tester);
      sync.put(newer);
      await from(tester, 'hidden');
      await tester.pump(const Duration(hours: 1));
      await quit(tester);
      expect([...sync.calls, ...installed], isEmpty);
      await close(tester);
    });

    testWidgets('that could not be fetched is tried again later', (tester) async {
      await begin(tester);
      sync.refuse = 'No connection.';
      sync.put(newer);
      await tester.pump(const Duration(minutes: 9));
      sync.put(newer);
      await tester.pump();
      expect(sync.calls, ['fetch']);
      sync.refuse = null;
      await from(tester, 'hidden');
      await tester.pump(const Duration(minutes: 2));
      await tester.pump(const Duration(seconds: 31));
      expect(sync.calls, ['fetch', 'fetch']);
      expect(installed, hasLength(1));
      await close(tester);
    });

    for (final phone in [false, true]) {
      testWidgets('can be looked for by hand, ${phone ? 'on a phone' : 'on a computer'}', (tester) async {
        device.isMobile = phone;
        settings.autoUpdate = false;
        await begin(tester);
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();
        final button = find.widgetWithText(OutlinedButton, 'Check now');
        Future<void> check() async {
          await tester.ensureVisible(button);
          await tester.pumpAndSettle();
          await tester.tap(button);
          await tester.pump();
          expect(find.text('Checking'), findsOneWidget);
          await tester.pump(const Duration(seconds: 1));
          await tester.pump();
        }

        expect(find.text('You have version $appVersion.'), findsOneWidget);
        await check();
        expect(find.text('Version $appVersion is the newest one.'), findsOneWidget);
        sync.refuse = 'GitHub did not answer.';
        await check();
        expect(find.text('GitHub did not answer.'), findsOneWidget);
        expect(find.textContaining('newest'), findsNothing);
        sync
          ..refuse = null
          ..found = newer;
        await check();
        expect(find.text('Version 0.9.0 is ready'), findsWidgets);
        expect(button, findsNothing);
        expect(sync.calls.where((c) => c != 'wake'), ['check', 'check', 'check'],
            reason: 'switched off, nothing is fetched without the button');
        await tester.tap(find.widgetWithText(FilledButton, 'Update').last);
        await tester.pumpAndSettle();
        expect(installed, [('new.exe', device.AfterInstall.show)]);
        await close(tester);
      });
    }

    testWidgets('has a switch in the settings', (tester) async {
      await begin(tester);
      await press(tester, LogicalKeyboardKey.comma);
      final row = find.text('Update by itself');
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      expect(find.text('Choose folder for updates'), findsNothing);
      await tester.tap(find
          .descendant(
              of: find.ancestor(of: row, matching: find.byType(MergeSemantics)),
              matching: find.byType(Switch))
          .first);
      await tester.pumpAndSettle();
      expect(sync.calls, ['web null']);
      expect(Settings(data: settings.data, defaultFolder: root.path).autoUpdate, isFalse);
      await close(tester);
    });
  });

  testWidgets('the icon next to the clock tells about sync and starts notes', (tester) async {
    const channel = MethodChannel('tailleaf/device');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <(String, Object?)>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add((call.method, call.arguments));
      return call.method == 'tray' ? true : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<void> from(String method) async {
      await messenger.handlePlatformMessage(
          channel.name, channel.codec.encodeMethodCall(MethodCall(method)), (_) {});
      await tester.pumpAndSettle();
    }

    List<Object?> texts() => [for (final c in calls) if (c.$1 == 'tray') c.$2];
    final sync = FakeSync();
    await start(tester, sync: sync);
    expect(texts(), ['Tailleaf']);
    sync.put(const SyncState(
        network: true, devices: [DeviceState(id: 'a', name: 'Phone', mobile: true, connected: true, left: 0)]));
    sync.put(const SyncState(
        network: true, devices: [DeviceState(id: 'a', name: 'Phone', mobile: true, connected: true, left: 0)]));
    await tester.pump();
    expect(texts(), ['Tailleaf', 'Tailleaf: in sync'], reason: 'only when it changes');

    // Closing says once that the app goes on.
    await from('hidden');
    await from('hidden');
    expect(calls.where((c) => c.$1 == 'tell'), hasLength(1));

    // A new note, also with a dialog open, ready to type.
    await press(tester, LogicalKeyboardKey.comma);
    expect(find.text('Settings'), findsOneWidget);
    await from('newNote');
    expect(find.text('Settings'), findsNothing);
    tester.testTextInput.enterText('# From the icon\n\ntext');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(at('From the icon.md').existsSync(), isTrue);

    settings.tray = false;
    await tester.pump();
    expect(texts().last, isNull);
    expect(
        Settings(data: Directory(p.join(temp.path, 'data')), defaultFolder: root.path).tray, isFalse);
    await close(tester);
  });

  testWidgets('leaving and coming straight back does not put sync to sleep', (tester) async {
    await start(tester, size: const Size(400, 800));
    final sync = store.sync = FakeSync();
    void go(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);
    const away = [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused];
    const back = [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed];

    // As when Android makes a new screen: the last save is not done yet.
    go([...away, ...back]);
    await tester.pumpAndSettle();
    expect(sync.calls.last, 'wake');

    go(away);
    await tester.pump();
    await tester.pump();
    expect(sync.calls.last, 'sleep');
    go(back);
    await tester.pumpAndSettle();
    expect(sync.calls.last, 'wake');
    await close(tester);
  });

  testWidgets('back in front, the system hears again which colour its icons need', (tester) async {
    await start(tester, size: const Size(400, 800));
    var told = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setSystemUIOverlayStyle') told++;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(told, 1);
    await close(tester);
  });

  testWidgets('one key from start to a new note, which saves itself', (tester) async {
    await start(tester);
    expect(find.text('Write your first note'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.keyN);
    // Goes to whatever has the focus, so this also proves the editor has it.
    tester.testTextInput.enterText('# Plan\n\nfirst step');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(at('Plan.md').readAsStringSync(), '# Plan\n\nfirst step');
    expect(find.descendant(of: find.byType(NoteListPane), matching: find.text('Plan')), findsOneWidget);
    expect(find.text('first step'), findsOneWidget);
    await close(tester);
  });

  testWidgets('search, open with Enter, clear with Escape', (tester) async {
    at('one.md').writeAsStringSync('One\n\nabout rivers');
    at('two.md').writeAsStringSync('Two\n\nabout stones');
    await start(tester);
    await press(tester, LogicalKeyboardKey.keyF);
    tester.testTextInput.enterText('riv');
    await tester.pumpAndSettle();
    expect(find.text('Two'), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(tester.widget<NoteEditor>(find.byType(NoteEditor)).controller.text, contains('rivers'));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Two'), findsOneWidget);
    await close(tester);
  });

  testWidgets('a ticked box is saved, and Markdown can be shown', (tester) async {
    at('one.md').writeAsStringSync('# One\n\n- [ ] milk');
    await start(tester);
    await tester.tap(find.text('One'));
    await tester.pumpAndSettle();
    final editor = find.byType(NoteEditor);
    final controller = tester.widget<NoteEditor>(editor).controller;
    expect(controller.showMarks, isFalse);
    controller.toggleTask(2);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(at('one.md').readAsStringSync(), '# One\n\n- [x] milk');

    await tester.tap(find.byTooltip('Show Markdown'));
    await tester.pumpAndSettle();
    expect(controller.showMarks, isTrue);
    expect(Settings(data: settings.data, defaultFolder: root.path).showMarks, isTrue);
    await press(tester, LogicalKeyboardKey.slash);
    expect(controller.showMarks, isFalse);
    expect(at('one.md').readAsStringSync(), '# One\n\n- [x] milk');
    await close(tester);
  });

  testWidgets('delete and undo', (tester) async {
    at('one.md').writeAsStringSync('One');
    await start(tester);
    await tester.tap(find.text('One'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete note'));
    await tester.pumpAndSettle();
    expect(at('one.md').existsSync(), isFalse);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(at('one.md').readAsStringSync(), 'One');
    expect(find.byType(NoteEditor), findsOneWidget);
    await close(tester);
  });

  testWidgets('a failed save is shown and tried again', (tester) async {
    at('one.md').writeAsStringSync('One');
    await start(tester);
    await tester.tap(find.text('One'));
    await tester.pumpAndSettle();
    store.broken = true;
    tester.widget<NoteEditor>(find.byType(NoteEditor)).controller.text = 'One, changed';
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.textContaining('Not saved'), findsOneWidget);
    store.broken = false;
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.textContaining('Not saved'), findsNothing);
    expect(at('one.md').readAsStringSync(), 'One, changed');
    await close(tester);
  });

  testWidgets('a narrow screen shows one thing at a time', (tester) async {
    at('one.md').writeAsStringSync('One\n\ntext');
    await start(tester, size: const Size(390, 800));
    expect(find.byType(NoteEditor), findsNothing);
    await tester.tap(find.text('One'));
    await tester.pumpAndSettle();
    expect(find.byType(NoteListPane), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(NoteListPane), findsOneWidget);
    await close(tester);
  });

  testWidgets('Back leaves the note, then the search, then the app', (tester) async {
    at('one.md').writeAsStringSync('One\n\nabout rivers');
    at('two.md').writeAsStringSync('Two\n\nabout stones');
    for (final size in const [Size(390, 800), Size(900, 400)]) {
      await start(tester, size: size);
      await tester.enterText(find.byType(TextField), 'riv');
      await tester.pumpAndSettle();
      await tester.tap(find.text('One'));
      await tester.pumpAndSettle();
      if (size.width < 720) {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(NoteEditor), findsNothing);
        expect(find.text('Two'), findsNothing, reason: 'still searching');
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Two'), findsOneWidget);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
      expect(await navigator.maybePop(), isFalse, reason: 'the next Back is for Android');
      await close(tester);
    }
  });

  testWidgets('a deleted note can be found and put back later', (tester) async {
    Directory(p.join(root.path, 'work')).createSync();
    at('work/one.md').writeAsStringSync('One\n\ntext');
    await start(tester, size: const Size(390, 800));
    await tester.longPress(find.text('One'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete note'));
    await tester.pump(const Duration(seconds: 1));
    // The message stays clear of the buttons below the list.
    expect(tester.getRect(find.text('Note deleted.')).bottom,
        lessThan(tester.getRect(find.byTooltip('New note')).top));
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsNothing);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Show deleted notes'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show deleted notes'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restore'));
    await tester.pumpAndSettle();
    expect(find.text('"One" is back in your notes.'), findsOneWidget);
    expect(at('work/one.md').readAsStringSync(), 'One\n\ntext');
    expect(find.text('Notes you delete can be brought back here.'), findsOneWidget);
    await close(tester);
  });

  testWidgets('the formatting bar is there while writing on a phone', (tester) async {
    at('one.md').writeAsStringSync('One\n\ntext');
    await start(tester, size: const Size(390, 800));
    await tester.tap(find.text('One'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Bold'), findsNothing, reason: 'only reading');
    await tester.tapAt(const Offset(200, 400));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Bold'), findsOneWidget);
    expect(find.textContaining('Ctrl'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Bold'), findsNothing);
    await close(tester);
  });

  test('only web and mail addresses are ever opened', () {
    for (final good in ['https://a.example/x?y=1', 'http://a.example', 'mailto:a@b.example', 'www.a.example']) {
      expect(device.webAddress(good), isNotNull, reason: good);
    }
    for (final bad in ['file:///C:/x.exe', 'C:\\x.exe', '\\\\host\\x', 'javascript:x', 'ms-settings:x', 'notes.md', 'https:', 'mailto:', '']) {
      expect(device.webAddress(bad), isNull, reason: bad);
    }
  });

  testWidgets('settings fill a narrow screen, and Back leaves them', (tester) async {
    await start(tester, size: const Size(390, 800));
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('Done'), findsNothing);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsNothing);

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    // Turned sideways there is room for a dialog. Done stays in sight without scrolling.
    tester.view.physicalSize = const Size(800, 390);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('Done').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsNothing);
    await close(tester);
  });

  testWidgets('search counts and marks what it found', (tester) async {
    at('one.md').writeAsStringSync('One\n\nan oak board');
    at('two.md').writeAsStringSync('Two\n\npine');
    await start(tester);
    expect(find.text('2 notes'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'oak');
    await tester.pumpAndSettle();
    expect(find.text('1 of 2 notes'), findsOneWidget);
    final row = tester.widget<Text>(find.text('an oak board'));
    final words = <String>[];
    row.textSpan!.visitChildren((span) {
      if (span is TextSpan && span.style?.color == Palette.light.accent) words.add(span.text!);
      return true;
    });
    expect(words, ['oak']);
    await close(tester);
  });

  testWidgets('dates follow the country of the device', (tester) async {
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    final now = DateTime(2026, 12, 31);
    for (final (locale, day, older) in const [
      (Locale('en', 'US'), 'Nov 14', 'Aug 2, 2025'),
      (Locale('en', 'GB'), '14 Nov', '2 Aug 2025'),
    ]) {
      tester.platformDispatcher.localeTestValue = locale;
      await tester.pumpWidget(MaterialApp(home: Container(key: ValueKey(locale))));
      final context = tester.element(find.byKey(ValueKey(locale)));
      expect(shortDate(context, DateTime(2026, 11, 14), now), day);
      expect(shortDate(context, DateTime(2025, 8, 2), now), older);
      expect(shortDate(context, DateTime(2026, 12, 28), now), 'Mon');
    }
  });

  test('switches and dark dialogs can be told from what is behind them', () {
    double contrast(Color a, Color b) {
      final (x, y) = (a.computeLuminance() + 0.05, b.computeLuminance() + 0.05);
      return x > y ? x / y : y / x;
    }

    for (final brightness in Brightness.values) {
      final theme = themeFor(brightness);
      final dialog = theme.dialogTheme.backgroundColor!;
      for (final part in [theme.switchTheme.trackOutlineColor!, theme.switchTheme.thumbColor!]) {
        expect(contrast(part.resolve({})!, dialog), greaterThan(3));
      }
    }
    final dialog = themeFor(Brightness.dark).dialogTheme;
    final edge = (dialog.shape! as RoundedRectangleBorder).side.color;
    final behind = Color.alphaBlend(Colors.black54, Palette.dark.page);
    // ignore: avoid_print
    print('edge of a dark dialog: ${contrast(edge, behind).toStringAsFixed(2)}:1');
    expect(contrast(edge, behind), greaterThan(3));
  });

  testWidgets('the theme is remembered, and settings fit a small window', (tester) async {
    await start(tester, size: const Size(360, 400));
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(Theme.of(tester.element(find.text('Dark'))).brightness, Brightness.dark);
    expect(Settings(data: settings.data, defaultFolder: 'x').theme, ThemeMode.dark);
    await close(tester);
  });

  testWidgets('text twice as large still fits', (tester) async {
    at('one.md').writeAsStringSync('A rather long title for a note\n\nand some more text here');
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await start(tester, size: const Size(390, 800));
    await tester.tap(find.textContaining('A rather'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  test('pasted Windows line breaks become plain ones, others stay', () {
    TextEditingValue value(String text, int cursor) =>
        TextEditingValue(text: text, selection: TextSelection.collapsed(offset: cursor));
    const formatter = PastedLineBreaks();
    expect(formatter.formatEditUpdate(value('ab', 1), value('ax\r\ny\r\nb', 7)),
        value('ax\ny\nb', 5));
    // This note already had one, and typing must not change that line.
    expect(formatter.formatEditUpdate(value('a\r\nb', 4), value('a\r\nbc', 5)),
        value('a\r\nbc', 5));
  });
}
