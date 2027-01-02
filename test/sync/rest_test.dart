import 'package:flutter_test/flutter_test.dart';
import 'package:tailleaf/vault/vault.dart';
import 'package:tailleaf/vault/vault_service.dart';

import 'apps.dart';

/// A phone that stays connected while its app is closed.
void main() {
  final apps = Apps();
  setUp(apps.setUp);
  tearDown(apps.tearDown);
  final start = apps.start, stop = apps.stop, until = apps.until, pair = apps.pair;
  final read = apps.read;

  late VaultService pc, phone;
  late OpenNote note;
  late Relay relay;
  const away = '127.0.0.2';

  /// Paired, and then left. What the phone sends to the computer and back goes through
  /// [relay].
  Future<void> begin({Duration heartbeat = const Duration(minutes: 5)}) async {
    relay = await Relay.start(away, apps.ports.first);
    addTearDown(relay.close);
    pc = await start('PC', shown: away, heartbeat: heartbeat);
    phone = await start('Phone', mobile: true);
    note = await pc.create('one\n\ntwo\n\nthree');
    await pair(pc, phone);
    await until(() => read('Phone', note.path) != null, 'first note');
    await phone.sync!.rest();
  }

  bool isQuiet() => !phone.sync!.state!.busy;

  Future<void> quiet() async {
    await until(() => phone.sync!.state!.busy, 'busy');
    await until(isQuiet, 'quiet');
  }

  Future<void> both(String text) async {
    final made = await pc.create(text);
    await until(() => read('Phone', made.path) != null, text);
  }

  test('gets and sends notes at once, and says nothing in between', () async {
    await begin();
    await quiet();
    final there = <int>[], here = <int>[];
    for (var i = 0; i < 15; i++) {
      final watch = Stopwatch()..start();
      var made = await pc.create('PC $i');
      await until(() => read('Phone', made.path) != null, 'note of the computer');
      there.add(watch.elapsedMilliseconds);
      if (i % 5 == 0) await until(isQuiet, 'quiet');
      watch.reset();
      made = await phone.create('Phone $i');
      await until(() => read('PC', made.path) != null, 'note of the phone');
      here.add(watch.elapsedMilliseconds);
    }
    there.sort();
    here.sort();
    // ignore: avoid_print
    print('to the phone ${there[7]} ms, longest ${there.last}; '
        'from the phone ${here[7]} ms, longest ${here.last}');
    expect(there[7], lessThan(1000));
    expect(here[7], lessThan(1000));

    await until(isQuiet, 'quiet');
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    final before = relay.chunks;
    await Future<void>.delayed(const Duration(seconds: 14));
    expect(relay.chunks, before, reason: 'an open app says something every 12 seconds');
    expect(phone.sync!.state!.anyConnected, isTrue);
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('answers the computer without getting busy, and for long', () async {
    await begin(heartbeat: const Duration(milliseconds: 500));
    await quiet();
    var busy = 0;
    final heard = phone.sync!.states.listen((s) => busy += s.busy ? 1 : 0);
    addTearDown(heard.cancel);
    final before = relay.chunks;
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(relay.chunks - before, inInclusiveRange(6, 30));
    expect(busy, 0);
    expect(phone.sync!.state!.anyConnected, isTrue);
    await both('still there');
  });

  test('waits without trying when the computer is off, which calls when it is back', () async {
    await begin();
    await stop(pc);
    await until(() => !phone.sync!.state!.anyConnected, 'noticed');
    await until(isQuiet, 'gave up', seconds: 25);
    final made = await phone.create('written meanwhile');
    final calls = relay.calls;
    await Future<void>.delayed(const Duration(seconds: 4));
    expect(relay.calls, calls);
    final watch = Stopwatch()..start();
    pc = await start('PC', shown: away);
    await until(() => read('PC', made.path) != null, 'the computer called');
    // ignore: avoid_print
    print('the computer was back after ${watch.elapsedMilliseconds} ms');
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    await both('after that');
    await until(isQuiet, 'quiet again');
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('is called by a computer that was off when the app was left', () async {
    relay = await Relay.start(away, apps.ports.first);
    addTearDown(relay.close);
    pc = await start('PC', shown: away);
    phone = await start('Phone', mobile: true);
    note = await pc.create('one');
    await pair(pc, phone);
    await until(() => read('Phone', note.path) != null, 'first note');
    await phone.sync!.stay(true);
    await both('before');
    await stop(pc);
    await until(() => !phone.sync!.state!.anyConnected, 'noticed');
    await phone.sync!.rest();
    await until(isQuiet, 'gave up', seconds: 25);
    final watch = Stopwatch()..start();
    pc = await start('PC', shown: away);
    await both('after');
    // ignore: avoid_print
    print('the computer called after ${watch.elapsedMilliseconds} ms');

    // Switched off: nobody calls any more, also not after another start of the computer.
    await phone.sync!.wake();
    await until(() => phone.sync!.state!.anyConnected, 'open again');
    await phone.sync!.stay(false);
    await both('switched off');
    // It says so a moment later.
    await until(() => pc.sync!.state!.anyConnected, 'the computer knows');
    await phone.sync!.sleep();
    await until(() => !pc.sync!.state!.anyConnected, 'asleep');
    await stop(pc);
    pc = await start('PC', shown: away);
    final made = await pc.create('nobody calls');
    await Future<void>.delayed(const Duration(seconds: 5));
    expect(read('Phone', made.path), isNull);
    expect(pc.sync!.state!.devices.single.problem, isNull);
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('notices a connection that died without a word', () async {
    await begin();
    await quiet();
    relay.freeze();
    // Nothing to do, so it does not know yet.
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(phone.sync!.state!.anyConnected, isTrue);
    final watch = Stopwatch()..start();
    final made = await phone.create('into the dark');
    await until(() => read('PC', made.path) != null, 'on a new connection', seconds: 20);
    expect(watch.elapsed, lessThan(const Duration(seconds: 16)));
    await until(isQuiet, 'quiet');

    // With a hint from Android nobody has to write first.
    relay.freeze();
    final calls = relay.calls;
    await phone.sync!.networkChanged();
    await until(() => relay.calls > calls, 'called again', seconds: 20);
    await both('there again');
    // The job of every 15 minutes finds out as well.
    await until(isQuiet, 'quiet');
    relay.freeze();
    await phone.sync!.syncOnce();
    await both('and again');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('goes on with the same connection when it is opened, and ends when switched off', () async {
    await begin();
    await quiet();
    for (var i = 0; i < 3; i++) {
      await phone.sync!.wake();
      await both('open $i');
      await phone.sync!.rest();
      await both('closed $i');
    }
    await phone.sync!.syncOnce();
    expect(relay.calls, 2, reason: 'one to pair and one for everything since');
    expect(phone.sync!.state!.anyConnected, isTrue);

    await phone.sync!.sleep();
    await until(() => !phone.sync!.state!.anyConnected, 'asleep');
    // The computer knows that, also later.
    await stop(pc);
    pc = await start('PC', shown: away);
    final made = await pc.create('not yet');
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(read('Phone', made.path), isNull);
    await phone.sync!.syncOnce();
    expect(read('Phone', made.path), 'not yet');
    await until(() => !phone.sync!.state!.anyConnected, 'asleep again');
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('a computer that thinks so wrongly learns it from the first call', () async {
    await begin();
    await quiet();
    await stop(pc);
    await phone.sync!.sleep();
    await Future<void>.delayed(const Duration(seconds: 6));
    pc = await start('PC', shown: away);
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(pc.sync!.state!.anyConnected, isFalse);
    expect(pc.sync!.state!.devices.single.problem, isNull);
  });

  test('with two computers and another phone', () async {
    await begin();
    final second = await start('PC 2'), other = await start('Phone 2', mobile: true);
    await phone.sync!.wake();
    for (final next in [pc, phone, other]) {
      await pair(second, next);
      await until(() => second.sync!.state!.code == null, 'code used');
    }
    await pair(phone, other);
    await phone.sync!.rest();
    await other.sync!.rest();
    for (var i = 0; i < 4; i++) {
      final from = [pc, phone, second, other][i];
      final made = await from.create('from $i');
      for (final name in ['PC', 'Phone', 'PC 2', 'Phone 2']) {
        await until(() => read(name, made.path) != null, '$i on $name');
      }
    }
    await until(() => !phone.sync!.state!.busy && !other.sync!.state!.busy, 'both quiet');
    // Phones do not keep each other awake.
    for (final s in [phone, other]) {
      expect(s.sync!.state!.devices.where((d) => d.mobile && d.connected), isEmpty);
      expect(s.sync!.state!.computerConnected, isTrue);
    }
  }, timeout: const Timeout(Duration(minutes: 1)));
}
