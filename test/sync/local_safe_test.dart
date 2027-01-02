import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:tailleaf/sync/local_network.dart';
import 'package:tailleaf/vault/vault_service.dart';

import 'apps.dart';

LocalNetwork home(String address, {String id = 'home', bool isPrivate = true}) => LocalNetwork(
    id: id, name: 'Home', address: address, prefix: 8, isPrivate: isPrivate);

/// Devices in one network, without Tailscale.
void main() {
  final apps = Apps();
  setUp(apps.setUp);
  tearDown(apps.tearDown);

  Future<VaultService> start(String name,
      {bool mobile = false,
      String tailnet = '',
      String? address,
      bool use = true,
      bool isPrivate = true,
      List<int>? at,
      String? secret}) async {
    final app = await apps.start(name,
        mobile: mobile,
        address: tailnet,
        local: home(address ?? (mobile ? '127.0.0.2' : '127.0.0.1'), isPrivate: isPrivate),
        at: at,
        secret: secret);
    await apps.until(() => app.sync!.state != null, 'sync');
    if (use) await app.sync!.useNetwork(true);
    return app;
  }

  Future<void> write(VaultService app, String text) async =>
      app.nameAfterTitle(await app.create(text));

  Future<void> arrives(String device, String path, String text, {int seconds = 15}) => apps
      .until(() => apps.read(device, path) == text, '$text on $device', seconds: seconds);

  test('who listens in learns nothing, and who changes something is thrown out', () async {
    final heard = <int>[];
    // The phone knows other ports, so all it says goes through the relays.
    final own = [for (final port in apps.ports) port + 200];
    final relays = [
      for (var i = 0; i < 4; i++)
        await Relay.start('127.0.0.1', own[i], to: apps.ports[i], heard: heard),
    ];
    try {
      final pc = await start('PC-of-Alexandra');
      var phone = await start('Phone-of-Alexandra', mobile: true, at: own);
      await write(pc, 'Zebra crossing');
      final text = await apps.code(pc);
      await phone.sync!.openPairing();
      await phone.sync!.enterCode(text);
      // The computer said where it really is, so the phone has to forget that.
      await apps.stop(phone);
      sqlite3.open('${apps.home.path}/Phone-of-Alexandra-sync.db')
        ..execute('UPDATE local SET port = ?', [own.first])
        ..close();
      phone = await start('Phone-of-Alexandra', mobile: true, at: own);
      await arrives('Phone-of-Alexandra', 'Zebra crossing.md', 'Zebra crossing');
      await write(phone, 'Quokka');
      await arrives('PC-of-Alexandra', 'Quokka.md', 'Quokka');
      final all = latin1.decode(heard).toLowerCase();
      expect(heard.length, greaterThan(2000));
      for (final word in [
        'zebra', 'quokka', 'alexandra', 'notes', 'pairing', 'digest', 'proof', '.md', //
        text.toLowerCase(), text.replaceAll('-', '').toLowerCase(),
        pc.sync!.state!.devices.single.id, phone.sync!.state!.devices.single.id,
      ]) {
        expect(all, isNot(contains(word)), reason: word);
      }

      // Whatever is done to what goes over the wire, the connection ends and nothing wrong
      // gets in.
      final random = Random(1);
      final tricks = [
        for (var i = 0; i < 2; i++)
          for (final trick in ['change', 'repeat', 'cut', 'swallow', 'earlier']) trick,
      ]..shuffle(random);
      final done = <String>[];
      // A swallowed message shows only by silence: 12 s until a ping, and 30 s without its answer.
      const patience = Duration(seconds: 45);
      final sinceTrick = Stopwatch()..start();
      var longest = Duration.zero;
      var earlier = Uint8List(0);
      for (final relay in relays) {
        relay.change = (data) {
          if (tricks.isEmpty || data.length < 60) return data;
          final before = earlier;
          earlier = data;
          // Some have to work, or nothing would be left to attack.
          if (before.isEmpty || random.nextInt(3) > 0) return data;
          final trick = tricks.removeLast();
          done.add(trick);
          sinceTrick.reset();
          switch (trick) {
            case 'change':
              final copy = Uint8List.fromList(data);
              copy[random.nextInt(copy.length)] ^= 1 << random.nextInt(8);
              return copy;
            case 'repeat':
              return Uint8List.fromList([...data, ...data]);
            case 'cut':
              return Uint8List.sublistView(data, 0, data.length - 7);
            case 'swallow':
              return Uint8List(0);
            default:
              return Uint8List.fromList([...before, ...data]);
          }
        };
      }
      for (var i = 0; i < 30 || tricks.isNotEmpty && i < 200; i++) {
        await write(pc, 'Note $i');
        sinceTrick.reset();
        while (apps.read('Phone-of-Alexandra', 'Note $i.md') != 'Note $i') {
          if (sinceTrick.elapsed > patience) fail('Note $i did not come after: $done');
          await Future<void>.delayed(const Duration(milliseconds: 3));
        }
        if (sinceTrick.elapsed > longest) longest = sinceTrick.elapsed;
      }
      expect(tricks, isEmpty);
      expect(apps.same('PC-of-Alexandra', 'Phone-of-Alexandra', {'Zebra', 'Quokka'}), isTrue);
      // ignore: avoid_print
      print('thrown out: $done, back after ${longest.inMilliseconds} ms at most');
    } finally {
      for (final relay in relays) {
        await relay.close();
      }
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
