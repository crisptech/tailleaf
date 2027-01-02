import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tailleaf/sync/local_network.dart';
import 'package:tailleaf/vault/vault_service.dart';

import 'apps.dart';

/// A phone at home whose app is closed, without Tailscale.
void main() {
  final apps = Apps();
  setUp(apps.setUp);
  tearDown(apps.tearDown);

  List<LocalNetwork> at(String address) =>
      [LocalNetwork(id: 'home', name: 'Home', address: address, prefix: 8)];

  late VaultService pc, phone;

  Future<void> begin() async {
    pc = await apps.start('PC', address: '');
    phone = await apps.start('Phone', mobile: true, address: '');
    await pc.sync!.setNetworks(at('127.0.0.1'));
    await phone.sync!.setNetworks(at('127.0.0.2'));
    await pc.sync!.useNetwork(true);
    await phone.sync!.useNetwork(true);
    await apps.pair(pc, phone);
    await phone.sync!.stay(true);
  }

  Future<Duration> arrives(VaultService from, String device, String text) async {
    final watch = Stopwatch()..start();
    final note = await from.create(text);
    await apps.until(() => apps.read(device, note.path) == text, text, seconds: 20);
    return watch.elapsed;
  }

  test('rests without a timer, and is called by a computer that was off', () async {
    await begin();
    await phone.sync!.rest();
    await apps.until(() => !phone.sync!.state!.busy, 'quiet');
    await arrives(pc, 'Phone', 'to the phone');
    await arrives(phone, 'PC', 'to the computer');

    await apps.stop(pc);
    await apps.until(() => !phone.sync!.state!.anyConnected, 'noticed');
    await apps.until(() => !phone.sync!.state!.busy, 'gave up', seconds: 25);
    pc = await apps.start('PC', address: '');
    await pc.sync!.setNetworks(at('127.0.0.7'));
    await arrives(pc, 'Phone', 'after a new start');
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('comes back at once when the computer gets another address', () async {
    await begin();
    for (final rests in [false, true]) {
      if (rests) await phone.sync!.rest();
      await pc.sync!.setNetworks(at('127.0.0.${rests ? 11 : 9}'));
      final took = await arrives(pc, 'Phone', 'moved, phone rests: $rests');
      // ignore: avoid_print
      print('back after ${took.inMilliseconds} ms');
      expect(took, lessThan(const Duration(seconds: 10)));
    }
  });

  test('a phone listens only where it met its computer', () async {
    await begin();
    await phone.sync!.closePairing();
    await arrives(pc, 'Phone', 'first');
    await phone.sync!.setNetworks(at('127.0.0.3'));
    await apps.until(() => phone.sync!.state!.anyConnected, 'found');
    Future<bool> listens(String address) async {
      for (final port in apps.ports) {
        try {
          (await Socket.connect(address, port, timeout: const Duration(milliseconds: 200)))
              .destroy();
          return true;
        } on SocketException {
          // Nobody there.
        }
      }
      return false;
    }

    await apps.until(() => listens('127.0.0.3'), 'listens');
    await apps.stop(pc);
    await phone.sync!.setNetworks(at('127.0.0.6'));
    await apps.state(phone, (s) => !s.anyConnected, 'gone');
    await apps.until(() async => !await listens('127.0.0.3'), 'the old address is free');
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(await listens('127.0.0.6'), isFalse);
  });
}
