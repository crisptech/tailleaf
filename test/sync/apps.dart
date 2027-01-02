import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/sync/local_network.dart';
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
      LocalNetwork? local,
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
        local: local,
        ports: at ?? ports,
        pagePorts: [for (var i = 1; i < 5; i++) port + 100 * i],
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

/// Compares what two devices have. [notes] is null while one of them writes.
extension SameNotes on Apps {
  Map<String, String>? notes(String name) {
    try {
      return {
        for (final file in Directory(p.join(home.path, name)).listSync(recursive: true))
          if (file is File && file.path.endsWith('.md') && !file.path.contains('.trash'))
            p.relative(file.path, from: p.join(home.path, name)): file.readAsStringSync(),
      };
    } on FileSystemException {
      return null;
    }
  }

  bool same(String one, String other, Set<String> words) {
    final here = notes(one), there = notes(other);
    return here != null &&
        there != null &&
        here.length == there.length &&
        here.entries.every((e) => there[e.key] == e.value) &&
        words.every((w) => here.values.any((text) => RegExp('$w\\b').hasMatch(text)));
  }
}

/// A network between two apps on this computer that can fail without telling them.
class Relay {
  Relay._(this._server, this.heard);

  /// Everything that went through, if someone listens.
  final List<int>? heard;

  /// Changes what goes through.
  Uint8List Function(Uint8List data)? change;

  /// [port] is where it listens, and [to] the port of the app behind it.
  static Future<Relay> start(String address, int port, {int? to, List<int>? heard}) async {
    final relay = Relay._(await ServerSocket.bind(address, port), heard);
    relay._server.listen((from) async {
      relay.calls++;
      final pair = _Pair();
      relay._pairs.add(pair);
      try {
        final other = await Socket.connect('127.0.0.1', to ?? port);
        pair.sockets.addAll([from, other]);
        relay._pass(pair, from, other);
        relay._pass(pair, other, from);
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
      heard?.addAll(data);
      to.add(change?.call(data) ?? data);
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
