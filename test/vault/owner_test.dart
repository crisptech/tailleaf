import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/sync/sync_engine.dart';
import 'package:tailleaf/vault/vault_service.dart';

const _port = 48230;

Future<void> _app((String, SendPort) setup) async {
  final (home, ready) = setup;
  final service = await VaultService.start(
    root: p.join(home, 'notes'),
    indexFile: p.join(home, 'index.db'),
    sync: SyncSetup(
      bookFile: p.join(home, 'sync.db'),
      name: 'Phone',
      mobile: true,
      address: '127.0.0.1',
      ports: const [_port],
    ),
  );
  await service.refresh();
  await service.sync!.openPairing();
  ready.send(null);
  // The app is open.
  await Future<void>.delayed(const Duration(minutes: 1));
}

Future<bool> _listens() async {
  try {
    (await Socket.connect('127.0.0.1', _port, timeout: const Duration(seconds: 1))).destroy();
    return true;
  } on SocketException {
    return false;
  }
}

Future<bool> _until(bool wanted) async {
  for (var i = 0; i < 40; i++) {
    if (await _listens() == wanted) return true;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  return false;
}

void main() {
  test('when the app is gone, nothing goes on writing its notes', () async {
    final home = Directory.systemTemp.createTempSync('tailleaf-test-');
    Directory(p.join(home.path, 'notes')).createSync();
    final ready = ReceivePort();
    final app = await Isolate.spawn(_app, (home.path, ready.sendPort));
    await ready.first;
    expect(await _until(true), isTrue, reason: 'sync runs');
    app.kill(priority: Isolate.immediate);
    expect(await _until(false), isTrue, reason: 'sync has stopped');
    // On Windows this fails as long as someone has the files open.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    home.deleteSync(recursive: true);
  });
}
