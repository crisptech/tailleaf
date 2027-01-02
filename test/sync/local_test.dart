import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tailleaf/sync/local_network.dart';
import 'package:tailleaf/vault/vault.dart';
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

  test('two devices pair and sync without Tailscale', () async {
    final pc = await start('PC'), phone = await start('Phone', mobile: true);
    await write(pc, 'From the PC');
    await apps.pair(pc, phone);
    await arrives('Phone', 'From the PC.md', 'From the PC');
    await write(phone, 'From the phone');
    await arrives('PC', 'From the phone.md', 'From the phone');
    final (:network, :local) = (network: pc.sync!.state!.network, local: pc.sync!.state!.local!);
    expect((network, local.name, local.isUsed), (true, 'Home', true));
  });

  test('the computer can type the code of the phone', () async {
    final pc = await start('PC'), phone = await start('Phone', mobile: true);
    await write(phone, 'Hello');
    await apps.pair(phone, pc);
    await arrives('PC', 'Hello.md', 'Hello');
  });

  test('a device with Tailscale shows a code to one without', () async {
    // What the code says is the address in the tailnet, where the phone is not.
    final pc = await start('PC', tailnet: '127.9.9.9');
    final phone = await start('Phone', mobile: true);
    await write(pc, 'Hello');
    await apps.pair(pc, phone);
    await arrives('Phone', 'Hello.md', 'Hello');
  });

  test('nothing listens until the network is allowed, and not in a public one', () async {
    final pc = await start('PC', use: false);
    await pc.sync!.openPairing();
    Future<bool> listens() async {
      for (final port in apps.ports) {
        try {
          (await Socket.connect('127.0.0.1', port, timeout: const Duration(milliseconds: 300)))
              .destroy();
          return true;
        } on SocketException {
          // Nobody there.
        }
      }
      return false;
    }

    expect(await listens(), isFalse);
    await expectLater(pc.sync!.showCode(), throwsA(isA<VaultException>()));
    await pc.sync!.useNetwork(true);
    await apps.state(pc, (s) => s.network, 'the network');
    expect(await listens(), isTrue);
    await pc.sync!.useNetwork(false);
    await apps.until(() async => !await listens(), 'closed');

    final cafe = await start('Cafe', isPrivate: false, at: [for (final p in apps.ports) p + 100]);
    await cafe.sync!.openPairing();
    expect(cafe.sync!.state!.network, isFalse);
  });

  test('a choice is kept, and the devices find each other at new addresses', () async {
    var pc = await start('PC');
    final phone = await start('Phone', mobile: true);
    await apps.pair(pc, phone);
    await apps.stop(pc);
    await apps.state(phone, (s) => !s.anyConnected, 'gone');
    pc = await apps.start('PC', address: '', local: home('127.0.0.5'));
    await apps.state(phone, (s) => s.anyConnected, 'found again');
    await write(pc, 'Moved');
    await arrives('Phone', 'Moved.md', 'Moved');
  });

}
