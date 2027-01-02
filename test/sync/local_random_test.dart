import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tailleaf/sync/local_network.dart';
import 'package:tailleaf/vault/vault_service.dart';

import 'apps.dart';

/// Devices at home lose Tailscale and get it back, move to other addresses, and are
/// closed and killed while notes change on both sides. Nothing that was written is lost.
///
/// More: `flutter test --dart-define=ROUNDS=20 --dart-define=SEED=1`.
void main() {
  final apps = Apps();
  setUp(apps.setUp);
  tearDown(apps.tearDown);

  const rounds = int.fromEnvironment('ROUNDS', defaultValue: 2);
  const seed = int.fromEnvironment('SEED');

  test('with and without Tailscale, at new addresses all the time: 0 words lost', () async {
    final random = Random(seed + 9);
    var address = 2;

    /// The network at home, in which every device gets a new address now and then.
    List<LocalNetwork> home() => [
          LocalNetwork(id: 'home', name: 'Home', address: '127.0.1.${address++}', prefix: 8),
        ];
    // In the tests Tailscale is the address 127.0.0.1.
    var pc = await apps.start('PC');
    var phone = await apps.start('Phone', mobile: true);
    await apps.pair(pc, phone);
    for (final app in [pc, phone]) {
      await app.sync!.setNetworks(home());
      await app.sync!.useNetwork(true);
    }

    Future<VaultService> again(String name, {bool mobile = false, bool tailnet = false}) async {
      final app = await apps.start(name,
          mobile: mobile, asleep: mobile, address: tailnet ? '127.0.0.1' : '');
      await app.sync!.setNetworks(home());
      return app;
    }

    final words = <String>{};
    final done = <String, int>{};
    var next = 0;

    Future<void> write(VaultService on) async {
      final word = 'w${next++}';
      final notes = await on.list();
      if (notes.length < 5) {
        await on.create('$word\n\nmiddle\n\nend');
      } else {
        final note = await on.open(notes[random.nextInt(notes.length)].path);
        final lines = note.content.text.split('\n');
        lines.insert(random.nextInt(lines.length + 1), word);
        await on.save(note, lines.join('\n'));
      }
      words.add(word);
    }

    for (var round = 0; round < rounds; round++) {
      for (var i = 0; i < 60; i++) {
        final step = switch (random.nextInt(20)) {
          < 8 => 'write on both',
          < 11 => 'rest',
          < 13 => 'wake',
          13 => 'sleep',
          14 => 'other address of the computer',
          15 => 'other address of the phone',
          16 => 'once',
          17 => 'out of the house',
          18 => 'kill the phone',
          _ => 'restart the computer',
        };
        done[step] = (done[step] ?? 0) + 1;
        switch (step) {
          case 'write on both':
            await Future.wait([write(pc), if (random.nextBool()) write(phone)]);
          case 'rest':
            await phone.sync!.rest();
          case 'wake':
            await phone.sync!.wake();
          case 'sleep':
            await phone.sync!.sleep();
          case 'other address of the computer':
            await pc.sync!.setNetworks(home());
          case 'other address of the phone':
            await phone.sync!.setNetworks(home());
            await phone.sync!.networkChanged();
          case 'once':
            await phone.sync!.syncOnce();
          case 'out of the house':
            await phone.sync!.setNetworks(const []);
            await phone.sync!.networkChanged();
            await Future<void>.delayed(const Duration(milliseconds: 300));
            await phone.sync!.setNetworks(home());
            await phone.sync!.networkChanged();
          case 'kill the phone':
            await apps.stop(phone);
            phone = await again('Phone', mobile: true, tailnet: random.nextBool());
            await phone.refresh();
            if (random.nextBool()) await phone.sync!.rest();
          default:
            await apps.stop(pc);
            pc = await again('PC', tailnet: random.nextBool());
        }
        await Future<void>.delayed(Duration(milliseconds: random.nextInt(120)));
      }
      // It is closed in the end, and both still get everything.
      await phone.sync!.wake();
      await phone.sync!.rest();
      await phone.sync!.networkChanged();
      await apps.until(() => apps.same('Phone', 'PC', words), 'the same on both, with all ${words.length} words', seconds: 40);
      await apps.until(() => !phone.sync!.state!.busy, 'quiet', seconds: 30);
      expect(phone.sync!.state!.computerConnected, isTrue);
    }
    // ignore: avoid_print
    print('${words.length} words, 0 lost, $done');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
