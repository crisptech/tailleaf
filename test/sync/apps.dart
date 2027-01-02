import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/sync/sync_engine.dart';
import 'package:tailleaf/sync/sync_state.dart';
import 'package:tailleaf/update/updater.dart';
import 'package:tailleaf/vault/vault_service.dart';

/// Complete apps without screens, connected over real sockets on this computer.
class Apps {
  late Directory home;
  final running = <VaultService>{};
  // Windows sets ranges of ports aside for virtual machines, others each time.
  late int port;
  late List<int> ports;
  Future<void> findPorts() async {
    for (;;) {
      port = 48000 + Random().nextInt(8000);
      ports = [for (var i = 0; i < 4; i++) port + i, for (var i = 1; i < 5; i++) port - 5000 * i];
      try {
        for (final port in ports) {
          await (await ServerSocket.bind(InternetAddress.loopbackIPv4, port)).close();
        }
        return;
      } on SocketException {
        // Try others.
      }
    }
  }

  /// Each test has ports of its own. Apps of the test before may have called just before they
  /// stopped, and Windows tries again for two seconds if nobody listens.
  Future<void> setUp() async {
    await findPorts();
    home = Directory.systemTemp.createTempSync('tailleaf-test-');
  }

  Future<void> tearDown() async {
    for (final s in running) {
      await s.stop();
    }
    running.clear();
    home.deleteSync(recursive: true);
  }

  String boxes(String name) => p.join(home.path, '$name-boxes');

  Future<VaultService> start(String name,
      {bool mobile = false,
      String? shown,
      UpdateSetup? update,
      String? secret,
      List<int>? at,
      bool asleep = false,
      Duration heartbeat = const Duration(minutes: 5),
      String address = '127.0.0.1'}) async {
    final service = await VaultService.start(
      secret: secret,
      root: p.join(home.path, name),
      indexFile: p.join(home.path, '$name.db'),
      sync: SyncSetup(
        bookFile: p.join(home.path, '$name-sync.db'),
        name: name,
        mobile: mobile,
        address: address,
        shownAddress: shown,
        ports: at ?? ports,
        update: update,
        asleep: asleep,
        heartbeat: heartbeat,
        boxes: boxes(name),
      ),
    );
    running.add(service);
    await service.refresh();
    return service;
  }

  Future<void> stop(VaultService service) async {
    running.remove(service);
    await service.stop();
  }

  Future<void> until(FutureOr<bool> Function() done, String what, {int seconds = 15}) async {
    final watch = Stopwatch()..start();
    while (!await done()) {
      if (watch.elapsed > Duration(seconds: seconds)) fail('Waited too long: $what');
      await Future<void>.delayed(const Duration(milliseconds: 3));
    }
  }

  Future<SyncState> state(VaultService s, bool Function(SyncState) good, String what) async {
    await until(() => s.sync!.state != null && good(s.sync!.state!), what);
    return s.sync!.state!;
  }

  Future<String> code(VaultService s) async {
    await s.sync!.openPairing();
    await s.sync!.showCode();
    return (await state(s, (x) => x.code != null, 'code')).code!;
  }

  Future<void> pair(VaultService shows, VaultService types) async {
    final text = await code(shows);
    await types.sync!.openPairing();
    await types.sync!.enterCode(text);
    await state(shows, (x) => x.anyConnected, 'connected');
    await state(types, (x) => x.anyConnected, 'connected');
  }

  File file(String device, String path) => File(p.join(home.path, device, path));

  String? read(String device, String path) {
    try {
      return file(device, path).readAsStringSync();
    } on FileSystemException {
      return null;
    }
  }
}

/// A network between two apps on this computer that can fail without telling them.
class Relay {
  Relay._(this._server);

  static Future<Relay> start(String address, int port) async {
    final relay = Relay._(await ServerSocket.bind(address, port));
    relay._server.listen((from) async {
      relay.calls++;
      final pair = _Pair();
      relay._pairs.add(pair);
      try {
        final to = await Socket.connect('127.0.0.1', port);
        pair.sockets.addAll([from, to]);
        relay._pass(pair, from, to);
        relay._pass(pair, to, from);
      } on SocketException {
        relay.calls--;
        from.destroy();
      }
    });
    return relay;
  }

  final ServerSocket _server;
  final _pairs = <_Pair>[];
  int calls = 0;
  int chunks = 0;

  void _pass(_Pair pair, Socket from, Socket to) {
    void end() {
      if (!pair.frozen) to.destroy();
    }

    from.listen((data) {
      if (pair.frozen) return;
      chunks++;
      to.add(data);
    }, onDone: end, onError: (_) => end());
    to.done.ignore();
  }

  /// Connections go on, but nothing arrives any more. New ones work.
  void freeze() {
    for (final pair in _pairs) {
      pair.frozen = true;
    }
  }

  Future<void> close() async {
    for (final pair in _pairs) {
      for (final socket in pair.sockets) {
        socket.destroy();
      }
    }
    await _server.close();
  }
}

class _Pair {
  bool frozen = false;
  final sockets = <Socket>[];
}
