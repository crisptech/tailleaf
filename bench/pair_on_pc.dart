/// Pairs two folders on this computer over its real Tailscale address, or the one
/// given, so that the app can be watched while it syncs:
///
///   dart run bench/pair_on_pc.dart APP_FOLDER PEER_FOLDER [ADDRESS]
///
/// Open the first with TAILLEAF_VAULT_DIR, the second with sync_peer.dart.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/sync/sync_engine.dart';
import 'package:tailleaf/vault/vault_service.dart';

Future<VaultService> _open(
    String root, String name, String index, String book, String? address) async {
  final data = p.join(root, '.tailleaf');
  Directory(data).createSync(recursive: true);
  final service = await VaultService.start(
    root: root,
    indexFile: p.join(data, index),
    sync: SyncSetup(bookFile: p.join(data, book), name: name, mobile: false, address: address),
  );
  await service.refresh();
  await service.sync!.openPairing();
  return service;
}

Future<void> main(List<String> args) async {
  // The names that the app gives its files, see Settings.
  final id = sha256.convert(utf8.encode(p.canonicalize(args[0]))).toString().substring(0, 12);
  final app = await _open(args[0], 'Test app', 'index-$id.db', 'sync-$id.db', args.elementAtOrNull(2));
  final peer = await _open(args[1], 'Test peer', 'index.db', 'sync.db', args.elementAtOrNull(2));
  final states = app.sync!.states.asBroadcastStream();
  await app.sync!.showCode();
  final code = (await states.firstWhere((s) => s.code != null)).code!;
  final done = states
      .firstWhere((s) => s.devices.any((d) => d.connected && d.left == 0))
      .timeout(const Duration(seconds: 60));
  await peer.sync!.enterCode(code);
  await done;
  // Until every note has arrived.
  for (var i = 0; i < 60; i++) {
    if ((await app.list()).length == (await peer.list()).length) break;
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  stdout.writeln('${(await app.list()).length} notes here, ${(await peer.list()).length} there');
  await app.stop();
  await peer.stop();
  exit(0);
}
