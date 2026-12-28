/// The computer's side of sync without a window, to try a phone or emulator with.
///
///   dart run bench/sync_peer.dart FOLDER [ADDRESS] [ADDRESS THAT OTHERS CALL]
///
/// With the folder of an update in TAILLEAF_UPDATES it offers that to the phone.
///
/// Shows a pairing code if no device is paired, then prints every change. Lines
/// typed here: "w PATH TEXT" adds a line to a note, "q" ends it.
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
  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line == 'q') break;
    final parts = line.split(' ');
    if (parts.first != 'w' || parts.length < 3) continue;
    final note = await service.open(parts[1]);
    say('saving');
    await service.save(note, '${note.content.text}\n${parts.skip(2).join(' ')}');
    say('saved');
  }
  await service.stop();
  exit(0);
}
