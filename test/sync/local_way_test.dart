import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tailleaf/sync/local_network.dart';
import 'package:tailleaf/sync/pairing_code.dart';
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

  test('devices that were paired over Tailscale go on without it', () async {
    var pc = await start('PC', tailnet: '127.0.0.1', use: false);
    var phone = await start('Phone', tailnet: '127.0.0.1', mobile: true, use: false);
    await apps.pair(pc, phone);
    await apps.stop(phone);
    await write(pc, 'While away');
    phone = await start('Phone', mobile: true);
    await pc.sync!.useNetwork(true);
    await arrives('Phone', 'While away.md', 'While away');
    await apps.stop(pc);
    await write(phone, 'And back');
    pc = await start('PC');
    await arrives('PC', 'And back.md', 'And back');
  });

  test('devices that paired at home also find each other over Tailscale', () async {
    final pc = await start('PC', tailnet: '127.0.0.1');
    var phone = await start('Phone', mobile: true);
    await apps.pair(pc, phone);
    await apps.stop(phone);
    await pc.sync!.useNetwork(false);
    await write(pc, 'On the way');
    // The tests have no address of Tailscale, and the devices only believe those.
    phone = await apps.start('Phone', mobile: true, local: home('127.0.0.2'));
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(apps.read('Phone', 'On the way.md'), isNull);
  });

  test('wrong codes do not pair, and after five the code is gone', () async {
    final pc = await start('PC'), phone = await start('Phone', mobile: true);
    final code = PairingCode.read(await apps.code(pc))!;
    await phone.sync!.openPairing();
    for (var i = 0; i < 5; i++) {
      final wrong = PairingCode.make(code.address(InternetAddress('127.0.0.1')), code.portStep);
      await expectLater(phone.sync!.enterCode('$wrong'),
          throwsA(isA<VaultException>().having((e) => e.message, 'message', contains('not right'))));
    }
    await apps.state(pc, (s) => s.code == null, 'the code is gone');
    await expectLater(phone.sync!.enterCode('$code'), throwsA(isA<VaultException>()));
    expect(pc.sync!.state!.devices, isEmpty);
    expect(phone.sync!.state!.devices, isEmpty);
  });

  test('a removed device gets nothing any more', () async {
    final pc = await start('PC'), phone = await start('Phone', mobile: true);
    await apps.pair(pc, phone);
    await pc.sync!.removeDevice(pc.sync!.state!.devices.single.id);
    await write(pc, 'Secret');
    await apps.state(phone, (s) => !s.anyConnected, 'out');
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(apps.read('Phone', 'Secret.md'), isNull);
  });

}
