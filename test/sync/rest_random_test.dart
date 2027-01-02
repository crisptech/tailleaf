import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/vault/vault_service.dart';

import 'apps.dart';

/// A phone is opened, closed, killed and cut off at any moment while notes change on
/// both sides, and nothing that was written is lost.
///
/// More: `flutter test --dart-define=ROUNDS=20 --dart-define=SEED=1`.
void main() {
  final apps = Apps();
  setUp(apps.setUp);
  tearDown(apps.tearDown);

  const rounds = int.fromEnvironment('ROUNDS', defaultValue: 2);
  const seed = int.fromEnvironment('SEED');

  test('open, closed, killed and cut off in any order: 0 words lost', () async {
    const away = '127.0.0.2';
    final random = Random(seed + 9);
    final relay = await Relay.start(away, apps.ports.first);
    addTearDown(relay.close);
    var pc = await apps.start('PC', shown: away);
    var phone = await apps.start('Phone', mobile: true);
    await apps.pair(pc, phone);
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

    Map<String, String> notes(String name) => {
          for (final file in Directory(p.join(apps.home.path, name)).listSync(recursive: true))
            if (file is File && file.path.endsWith('.md') && !file.path.contains('.trash'))
              p.relative(file.path, from: p.join(apps.home.path, name)): file.readAsStringSync(),
        };

    for (var round = 0; round < rounds; round++) {
      for (var i = 0; i < 60; i++) {
        final step = switch (random.nextInt(20)) {
          < 8 => 'write on both',
          < 11 => 'rest',
          < 13 => 'wake',
          13 => 'sleep',
          14 || 15 => 'network',
          16 => 'once',
          17 => 'freeze',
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
          case 'network':
            await phone.sync!.networkChanged();
          case 'once':
            await phone.sync!.syncOnce();
          case 'freeze':
            relay.freeze();
          case 'kill the phone':
            await apps.stop(phone);
            phone = await apps.start('Phone', mobile: true, asleep: true);
            await phone.refresh();
            if (random.nextBool()) await phone.sync!.rest();
          default:
            await apps.stop(pc);
            pc = await apps.start('PC', shown: away);
        }
        await Future<void>.delayed(Duration(milliseconds: random.nextInt(120)));
      }
      // It is closed in the end, and both still get everything.
      await phone.sync!.wake();
      await phone.sync!.rest();
      await phone.sync!.networkChanged();
      await apps.until(() {
        final here = notes('Phone'), there = notes('PC');
        return here.length == there.length &&
            here.entries.every((e) => there[e.key] == e.value) &&
            words.every((w) => here.values.any((text) => RegExp('$w\\b').hasMatch(text)));
      }, 'the same on both, with all ${words.length} words', seconds: 40);
      await apps.until(() => !phone.sync!.state!.busy, 'quiet', seconds: 30);
      expect(phone.sync!.state!.computerConnected, isTrue);
    }
    // ignore: avoid_print
    print('${words.length} words, 0 lost, $done');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
