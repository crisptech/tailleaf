/// The computer's side of sync without a window, to try a phone or emulator with.
///
///   dart run bench/sync_peer.dart FOLDER [ADDRESS] [ADDRESS THAT OTHERS CALL]
///
/// With the folder of an update in TAILLEAF_UPDATES it offers that to the phone.
///
/// Shows a pairing code if no device is paired, then prints every change. Lines
/// typed here: "w PATH TEXT" adds a line to a note, "q" ends it. "box WORD PIN" opens a
/// private folder, or makes one, then "p TEXT" writes a note in it and "in PATH" moves
/// one there.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:tailleaf/sync/sync_engine.dart';
import 'package:tailleaf/update/updater.dart';
import 'package:tailleaf/update/version.dart';
import 'package:tailleaf/vault/vault_service.dart';

Future<void> main(List<String> args) async {
  final root = args[0];
  final data = p.join(root, '.tailleaf');
  final updates = Platform.environment['TAILLEAF_UPDATES'];
  Directory(data).createSync(recursive: true);
  final watch = Stopwatch()..start();
  // ignore: avoid_print
  void say(String text) => print('${watch.elapsedMilliseconds.toString().padLeft(7)} ms  $text');

  final service = await VaultService.start(
    root: root,
    indexFile: p.join(data, 'index.db'),
    sync: SyncSetup(
      bookFile: p.join(data, 'sync.db'),
      name: 'Test PC',
      mobile: false,
      boxes: p.join(data, 'boxes'),
      address: args.elementAtOrNull(1),
      shownAddress: args.elementAtOrNull(2),
      update: updates == null
          ? null
          : UpdateSetup(
              home: p.join(data, 'update'), platform: 'windows_x64', build: appBuild, folder: updates),
    ),
  );
  final sync = service.sync!;
  final seen = <String, String>{};
  Future<void> show() async {
    for (final note in await service.list()) {
      final text = (await service.open(note.path)).content.text;
      if (seen[note.path] != text) say('note "${note.path}": ${jsonEncode(text)}');
      seen[note.path] = text;
    }
  }

  service.changes.listen((_) => show());
  sync.states.listen((state) {
    for (final d in state.devices) {
      say('${d.name}: ${d.connected ? 'connected' : 'away'}, ${d.left} left ${d.problem ?? ''}');
    }
  });
  await service.refresh();
  await show();
  await sync.openPairing();
  if (sync.state!.devices.isEmpty) {
    await sync.showCode();
    await sync.states.firstWhere((state) => state.code != null);
    say('code ${sync.state!.code}');
  }
  BoxService? box;
  final boxes = p.join(data, 'boxes');
  sync.letters.listen((id) {
    say('letters for a private folder');
    if (box?.box == id) box!.readLetters();
  });
  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line == 'q') break;
    final parts = line.split(' ');
    switch (parts) {
      case ['box', final word, final pin]:
        var ids = await BoxService.find(boxes, word);
        if (ids.isEmpty) {
          await BoxService.make(boxes, word, pin);
          ids = await BoxService.find(boxes, word);
        }
        box = await BoxService.start(
            BoxSetup(home: boxes, ids: ids, name: 'Test PC', mobile: false),
            secret: pin);
        box.written.listen((_) => sync.lettersChanged());
        box.changes.listen((_) async => say('private: ${[
              for (final n in await box!.list())
                jsonEncode((await box!.open(n.path)).content.text),
            ]}'));
        await box.refresh();
        await sync.lettersChanged();
        say('private folder open');
        continue;
      case ['p', ...final words]:
        final note = await box!.create(words.join(' '));
        say('private note "${note.path}" written');
        continue;
      case ['in', final path]:
        final note = await service.take(path);
        final gone = await sync.moveAway(note, await box!.moveIn(note));
        await sync.movedAway();
        say('moved $path: $gone');
        continue;
    }
    if (parts.first != 'w' || parts.length < 3) continue;
    final note = await service.open(parts[1]);
    say('saving');
    await service.save(note, '${note.content.text}\n${parts.skip(2).join(' ')}');
    say('saved');
  }
  await box?.stop();
  await service.stop();
  exit(0);
}
