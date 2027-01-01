import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/sync/pairing_code.dart';
import 'package:tailleaf/sync/sync_engine.dart';
import 'package:tailleaf/sync/sync_state.dart';
import 'package:tailleaf/update/updater.dart';
import 'package:tailleaf/vault/key_file.dart';
import 'package:tailleaf/vault/picture_name.dart';
import 'package:tailleaf/vault/vault.dart';
import 'package:tailleaf/vault/vault_service.dart';

import '../update/maker.dart';
import '../vault/fake_pictures.dart';

/// Two complete apps without screens, connected over real sockets on this computer.
void main() {
  late Directory home;
  final running = <VaultService>{};
  // Windows sets ranges of ports aside for virtual machines, others each time.
  late int port;
  late List<int> ports;
  setUpAll(() async {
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
  });

  setUp(() => home = Directory.systemTemp.createTempSync('tailleaf-test-'));
  tearDown(() async {
    for (final s in running) {
      await s.stop();
    }
    running.clear();
    home.deleteSync(recursive: true);
  });

  String boxes(String name) => p.join(home.path, '$name-boxes');

  Future<VaultService> start(String name,
      {bool mobile = false,
      String? shown,
      UpdateSetup? update,
      String? secret,
      List<int>? at,
      bool asleep = false,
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

  test('a code says where the device is', () {
    final random = Random(1);
    final mine = InternetAddress('100.101.102.103');
    for (var i = 0; i < 2000; i++) {
      final other = InternetAddress(
          '100.${64 + random.nextInt(64)}.${random.nextInt(256)}.${random.nextInt(256)}');
      final step = random.nextInt(4);
      final made = PairingCode.make(other, step);
      final text = '$made';
      expect(text, matches(RegExp(r'^[0-9A-HJKMNP-TV-Z]{4}(-[0-9A-HJKMNP-TV-Z]{4}){2}$')));
      final back = PairingCode.read(' ${text.toLowerCase().replaceAll('0', 'o')} ')!;
      expect(back.address(mine), other);
      expect(back.portStep, step);
      expect(back.secret, made.secret);
    }
    expect(PairingCode.read('ABCD-EFGH'), isNull);
  });

  test('pairs, sends notes both ways, and each save at once', () async {
    final pc = await start('PC');
    final phone = await start('Phone', mobile: true);
    await pc.create('from the PC');
    final note = await phone.create('from the phone');
    await phone.nameAfterTitle(note);
    await pair(pc, phone);
    expect(pc.sync!.state!.devices.single.name, 'Phone');
    expect(phone.sync!.state!.devices.single.name, 'PC');
    expect(pc.sync!.state!.code, isNull, reason: 'a code works once');
    await until(() async => (await pc.list()).length == 2 && (await phone.list()).length == 2, 'all');

    var open = await pc.open('from the phone.md');
    final delays = <double>[];
    for (var i = 0; i < 30; i++) {
      final watch = Stopwatch()..start();
      open = (await pc.save(open, 'from the phone, edit $i')).note;
      await until(() => read('Phone', open.path) == open.content.text, 'edit $i');
      delays.add(watch.elapsedMicroseconds / 1000);
    }
    delays.sort();
    // ignore: avoid_print
    print('from save to file on the other device: median ${delays[15]} ms, worst ${delays.last} ms');
    expect(delays[15], lessThan(200));
  });

  test('a note moved into a private folder reaches the other device sealed', () async {
    final pc = await start('PC');
    final phone = await start('Phone', mobile: true);
    final picture = await pc.addPicture(fakePicture(5, length: 600000));
    final note = await pc.create('My diary\nvery hidden\n$picture');
    final other = await pc.create('stays here');
    await pair(pc, phone);
    await until(() async => (await phone.list()).length == 2, 'both notes');
    final shown = PictureName.all(note.content.text).single;
    await until(() => file('Phone', shown).existsSync(), 'the picture');

    await BoxService.make(boxes('PC'), 'red lamp', '482913');
    await pc.sync!.lettersChanged();
    Future<BoxService> open(String name) async {
      final ids = await BoxService.find(boxes(name), 'red lamp');
      final box = await BoxService.start(
          BoxSetup(home: boxes(name), ids: ids, name: name, mobile: name == 'Phone'),
          secret: '482913');
      running.add(box);
      await box.refresh();
      return box;
    }

    final private = await open('PC');
    private.written.listen((_) => pc.sync!.lettersChanged());
    final taken = await pc.take(note.path);
    final letter = await private.moveIn(taken);
    expect(await pc.sync!.moveAway(taken, letter), isTrue);
    await pc.sync!.movedAway();
    expect(await pc.sync!.moveAway(taken, letter), isFalse);
    expect([for (final n in await pc.list()) n.path], [other.path]);
    await until(() => !file('Phone', note.path).existsSync(), 'gone from the phone');
    await until(() => !file('Phone', shown).existsSync(), 'the picture gone as well');
    expect(await phone.trash(), isEmpty);
    expect((await phone.list()).single.path, other.path);
    expect(phone.sync!.state!.devices.single.left, 0);

    // Nothing of it can be found in any file of either device.
    await Future<void>.delayed(const Duration(milliseconds: 1300));
    for (final entry in home.listSync(recursive: true).whereType<File>()) {
      expect(entry.path.toLowerCase(), isNot(contains('diary')));
      if (p.extension(entry.path) == '.dll') continue;
      final text = latin1.decode(entry.readAsBytesSync());
      for (final secret in ['diary', 'hidden', 'red lamp', shown, '482913']) {
        expect(text.contains(secret), isFalse, reason: '$secret in ${entry.path}');
      }
    }

    final there = await open('Phone');
    there.written.listen((_) => phone.sync!.lettersChanged());
    await until(() async => (await there.list()).length == 1, 'in the other private folder');
    final moved = await there.open((await there.list()).single.path);
    expect(moved.content.text, note.content.text);
    expect(await there.picture(shown), hasLength(600000));

    // From now on each save arrives, while both are open.
    pc.sync!.letters.listen((_) => private.readLetters());
    await there.save(moved, '${moved.content.text}\nfrom the phone');
    await until(
        () async => (await private.open(taken.path)).content.text.endsWith('from the phone'),
        'a change comes back');
  });

  test('changes made apart are joined after a restart', () async {
    var pc = await start('PC');
    final phone = await start('Phone', mobile: true);
    final note = await pc.create('- milk');
    await pair(phone, pc);
    await until(() => read('Phone', note.path) == '- milk', 'first');
    await stop(pc);
    await state(phone, (x) => !x.anyConnected, 'noticed');
    await phone.save(await phone.open(note.path), '- milk\n- tea');
    file('PC', note.path).writeAsStringSync('- oat milk');
    pc = await start('PC');
    await until(
        () =>
            read('PC', note.path) == '- oat milk\n- tea' &&
            read('Phone', note.path) == '- oat milk\n- tea',
        'joined');
  });

  test('one device is encrypted, locked and back again, and sync needs no new pairing', () async {
    const passphrase = 'correct horse battery';
    var pc = await start('PC');
    final phone = await start('Phone', mobile: true);
    for (var i = 0; i < 20; i++) {
      await pc.create('note $i');
    }
    await pair(pc, phone);
    Future<void> same(String what) => until(() async {
          final texts = <Set<String>>[];
          for (final s in [pc, phone]) {
            texts.add({});
            for (final n in await s.list()) {
              try {
                texts.last.add('${n.path} ${(await s.open(n.path)).content.text}');
              } on VaultException {
                // Deleted since it was listed. Every other note has to be there at any moment.
                if (n.path != 'Untitled 2.md') rethrow;
                return false;
              }
            }
          }
          return texts[0].length == texts[1].length && texts[0].containsAll(texts[1]);
        }, what);
    await same('first');

    final place = VaultPlace(
        root: p.join(home.path, 'PC'),
        index: p.join(home.path, 'PC.db'),
        book: p.join(home.path, 'PC-sync.db'));
    await stop(pc);
    await VaultService.encrypt(place, passphrase);
    // Written while the other one is locked.
    final open = await phone.open('Untitled.md');
    await phone.save(open, 'changed on the phone');
    await phone.create('new on the phone');
    await phone.delete('Untitled 2.md');
    await expectLater(start('PC'), throwsA(isA<VaultLocked>()));
    pc = await start('PC', secret: passphrase);
    expect((await pc.list()).length, 20, reason: 'before the phone is there');
    await same('after encrypting');
    expect(await pc.list(), hasLength(20));
    expect((await pc.open('Untitled.md')).content.text, 'changed on the phone');
    expect(Directory(place.root).listSync(recursive: true).where((f) => f.path.endsWith('.md')), isEmpty);

    await stop(pc);
    await VaultService.decrypt(place, passphrase);
    await phone.create('after that');
    pc = await start('PC');
    await same('after turning it off');
    expect(await pc.list(), hasLength(21));
    expect(await pc.trash(), hasLength(1));
  });

  test('only the right code pairs, and five wrong ones end it', () async {
    final pc = await start('PC');
    final other = await start('Other');
    final right = await code(pc);
    await other.sync!.openPairing();
    final wrong = right.replaceRange(13, 14, right[13] == '0' ? '1' : '0');
    for (var i = 0; i < 5; i++) {
      await expectLater(other.sync!.enterCode(wrong), throwsA(isA<VaultException>()));
    }
    await expectLater(
        other.sync!.enterCode(right),
        throwsA(isA<VaultException>()
            .having((e) => e.message, 'message', contains('no longer valid'))));
    expect(pc.sync!.state!.devices, isEmpty);
    expect(other.sync!.state!.devices, isEmpty);
  });

  test('without a device or an open pairing screen there is no open port', () async {
    final pc = await start('PC');
    Future<bool> open() async {
      try {
        (await Socket.connect('127.0.0.1', port)).destroy();
        return true;
      } on SocketException {
        return false;
      }
    }

    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(await open(), isFalse);
    await pc.sync!.openPairing();
    expect(await open(), isTrue);
    await pc.sync!.closePairing();
    await until(() async => !await open(), 'closed again');
  });

  Future<void> take(int port) async {
    final other = await ServerSocket.bind('127.0.0.1', port);
    addTearDown(other.close);
  }

  test('pairing can be cancelled while nobody answers', () async {
    // Another program that takes the call and says nothing.
    const address = '127.0.0.40';
    final silent = await ServerSocket.bind(address, ports[1]);
    addTearDown(silent.close);
    final called = Completer<Socket>();
    silent.listen(called.complete);
    final phone = await start('Phone', mobile: true, address: address, at: [ports[0], ports[1]]);
    await phone.sync!.openPairing();
    final watch = Stopwatch()..start();
    final failed = expectLater(
        phone.sync!.enterCode(PairingCode.make(InternetAddress(address), 1).toString()),
        throwsA(isA<VaultException>().having((e) => e.message, 'message', contains('cancelled'))));
    final socket = await called.future;
    await phone.sync!.cancelEntering();
    await failed;
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)), reason: 'it took 8 s before');
    socket.destroy();
    // And the right code works afterwards.
    final pc = await start('PC', address: '127.0.0.41');
    final other = await start('Other', address: '127.0.0.41');
    await pair(pc, other);
  });

  test('a phone finds the computer again on whatever port that had to use', () async {
    // Each pair has its own address, so that all can move at the same time.
    Future<int> move(int place) async {
      final address = '127.0.0.${10 + place}';
      var pc = await start('PC$place', address: address);
      final phone = await start('Phone$place', mobile: true, address: address);
      await pair(pc, phone);
      await stop(pc);
      final watch = Stopwatch()..start();
      pc = await start('PC$place', at: [ports[place]], address: address);
      final note = await pc.create('moved');
      await until(() => read('Phone$place', note.path) == 'moved', 'found at place $place');
      return watch.elapsedMilliseconds;
    }

    // The phone itself has the second one.
    final waits = await Future.wait([for (var place = 2; place < 8; place++) move(place)]);
    // ignore: avoid_print
    print('found again on ${waits.length} other ports, after $waits ms');
  });

  for (final (what, says) in [('nonsense', 'HTTP/1.1 400 Bad Request\r\n\r\n'), ('nothing', '')]) {
    test('another program on the old port that says $what is passed over', () async {
      var pc = await start('PC');
      final phone = await start('Phone', mobile: true);
      await pair(pc, phone);
      final problems = <String>{};
      phone.sync!.states.listen((s) => problems.addAll([?s.devices.firstOrNull?.problem]));
      await stop(pc);
      final other = await ServerSocket.bind('127.0.0.1', port);
      addTearDown(other.close);
      final callers = <Socket>[];
      other.listen((s) {
        callers.add(s);
        s.listen((_) {}, onError: (_) {});
        s.add(says.codeUnits);
      });
      pc = await start('PC');
      final note = await pc.create('passed');
      await until(() => read('Phone', note.path) == 'passed', 'found behind it');
      expect(callers, isNotEmpty);
      expect(problems, isEmpty);
    });
  }

  test('a device that knows only the first four ports still pairs and syncs', () async {
    final pc = await start('PC');
    final old = await start('Phone', mobile: true, at: ports.sublist(0, 4));
    await pair(pc, old);
    final note = await pc.create('old and new');
    await until(() => read('Phone', note.path) == 'old and new', 'arrives');
  });

  test('devices pair and sync when all ports in a row are taken', () async {
    for (var step = 0; step < 4; step++) {
      await take(port + step);
    }
    final pc = await start('PC');
    final phone = await start('Phone', mobile: true);
    await pair(pc, phone);
    final note = await pc.create('apart');
    await until(() => read('Phone', note.path) == 'apart', 'arrives');
  });

  test('a removed device gets nothing more', () async {
    final pc = await start('PC');
    final phone = await start('Phone', mobile: true);
    await pair(pc, phone);
    await pc.sync!.removeDevice(pc.sync!.state!.devices.single.id);
    await pc.create('secret');
    final said = await state(phone, (x) => x.devices.single.problem != null, 'told');
    expect(said.anyConnected, isFalse);
    expect(said.devices.single.problem, contains('Pair them again'));
    expect(await phone.list(), isEmpty);
  });

  test('once a connection is closed, nothing more comes out of it', () async {
    final pc = await start('PC');
    for (var i = 0; i < 1000; i++) {
      File(p.join(home.path, 'PC', 'Note $i.md')).writeAsStringSync('# Note $i\n\n${'text $i ' * 200}');
    }
    await pc.refresh();
    final phone = await start('Phone', mobile: true);
    await pair(pc, phone);
    int files() => Directory(p.join(home.path, 'Phone')).listSync().whereType<File>().length;
    await until(() async => files() > 20, 'the first notes');
    await phone.sync!.removeDevice(phone.sync!.state!.devices.single.id);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final then = files();
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(then, lessThan(1000), reason: 'it was in the middle');
    expect(files(), then);
  });

  test('strangers and garbage do no harm', () async {
    final pc = await start('PC');
    final phone = await start('Phone', mobile: true);
    await pc.create('my text');
    await pair(pc, phone);
    final random = Random(2);
    for (var i = 0; i < 30; i++) {
      final socket = await Socket.connect('127.0.0.1', port);
      socket.add(Uint8List.fromList(switch (i % 3) {
        0 => [for (var n = random.nextInt(400); n >= 0; n--) random.nextInt(256)],
        1 => [0, 0, 0, 40, ...'{"app":"tailleaf","protocol":1,"id":"x"}'.codeUnits],
        _ => [0xFF, 0xFF, 0xFF, 0xFF],
      }));
      unawaited(socket.flush().catchError((_) {}));
      final heard = <int>[];
      await socket
          .listen(heard.addAll, onError: (_) {})
          .asFuture<void>()
          .timeout(const Duration(milliseconds: 60), onTimeout: () {})
          .catchError((_) {});
      socket.destroy();
      expect(String.fromCharCodes(heard), isNot(contains('my text')));
    }
    final note = await phone.create('still works');
    await until(() => read('PC', note.path) == 'still works', 'still works');
  });

  test('a line that breaks and changes bits loses and damages nothing', () async {
    final random = Random(3);
    var honest = false;
    var cuts = 0, lies = 0;
    final lines = <Socket>{};
    final proxy = await ServerSocket.bind('127.0.0.2', port);
    proxy.listen((near) async {
      final far = await Socket.connect('127.0.0.1', port);
      lines.addAll([near, far]);
      void end() {
        near.destroy();
        far.destroy();
      }

      void carry(Socket from, Socket to) => from.listen((data) {
            if (!honest && random.nextInt(6) == 0) {
              cuts++;
              return end();
            }
            if (!honest && random.nextInt(6) == 0) {
              lies++;
              data = Uint8List.fromList(data);
              data[random.nextInt(data.length)] ^= 1 << random.nextInt(8);
            }
            to.add(data);
          }, onDone: end, onError: (_) => end());
      unawaited(near.done.catchError((_) {}));
      unawaited(far.done.catchError((_) {}));
      carry(near, far);
      carry(far, near);
    });
    final pc = await start('PC', shown: '127.0.0.2');
    final phone = await start('Phone', mobile: true);
    honest = true;
    final note = await pc.create('start');
    await pair(pc, phone);
    await until(() => read('Phone', note.path) == 'start', 'first');
    honest = false;
    final must = <String>{};
    for (var i = 0; i < 150; i++) {
      final service = i.isEven ? pc : phone;
      final open = await service.open(note.path);
      must.add('w$i');
      final lines = open.content.text.split('\n')..insert(random.nextInt(3) == 0 ? 0 : 1, 'w$i');
      await service.save(open, lines.join('\n'));
      if (i % 10 == 0) must.add('n$i');
      if (i % 10 == 0) await service.create('n$i');
      await Future<void>.delayed(Duration(milliseconds: random.nextInt(80)));
    }
    honest = true;
    await until(() async {
      final a = await pc.list(), b = await phone.list();
      return a.length == 16 &&
          b.length == 16 &&
          a.every((n) => read('PC', n.path) == read('Phone', n.path));
    }, 'the same on both');
    final all = [for (final n in await pc.list()) read('PC', n.path)!].join('\n');
    final have = {for (final m in RegExp(r'[wn]\d+').allMatches(all)) m[0]!};
    expect(must.difference(have), isEmpty);
    // ignore: avoid_print
    print('$cuts cuts, $lies changed messages, ${must.length} texts, 0 lost');
    expect(cuts + lies, greaterThan(0));
    for (final line in lines) {
      line.destroy();
    }
    await proxy.close();
  });

  test('a new version of the app reaches the phone while notes go on', () async {
    final maker = Maker(1);
    final random = Random(1);
    final apk = Uint8List.fromList([for (var i = 0; i < 19 << 20; i++) random.nextInt(256)]);
    final dist = Directory(p.join(home.path, 'dist'));
    UpdateSetup update(String name, String platform, String? folder) => UpdateSetup(
        home: p.join(home.path, '$name-update'),
        platform: platform,
        build: 3,
        folder: folder,
        key: maker.key);
    final pc = await start('PC', update: update('PC', 'windows_x64', dist.path));
    final phone = await start('Phone', mobile: true, update: update('Phone', 'android_arm64', null));
    await pair(pc, phone);
    expect(phone.sync!.state!.update, isNull);

    maker.release(dist, 4, {'windows_x64': ('new.exe', [1, 2, 3]), 'android_arm64': ('new.apk', apk)});
    await pc.sync!.setUpdateFolder(null);
    await pc.sync!.setUpdateFolder(dist.path);
    await state(pc, (x) => x.update?.version == '0.4.0', 'offered on the PC');
    await state(phone, (x) => x.update?.version == '0.4.0', 'offered on the phone');

    final done = <double>[];
    final heard = phone.sync!.states.listen((s) => done.add(s.update?.done ?? 0));
    final watch = Stopwatch()..start();
    final fetched = phone.sync!.fetchUpdate();
    await pc.create('written meanwhile');
    await until(() async => (await phone.list()).isNotEmpty, 'the note');
    final note = watch.elapsedMilliseconds;
    expect(File(await fetched).readAsBytesSync(), apk);
    // ignore: avoid_print
    print('19 MB in ${watch.elapsedMilliseconds} ms, a note meanwhile after $note ms, ${done.length} steps shown');
    expect(File(await pc.sync!.fetchUpdate()).readAsBytesSync(), [1, 2, 3]);
    await heard.cancel();
  });

  group('a phone whose app is closed', () {
    late VaultService pc, phone;
    late OpenNote note;

    /// Paired, with one note on both, and then started by Android without a screen.
    Future<void> begin({UpdateSetup? update}) async {
      pc = await start('PC');
      phone = await start('Phone', mobile: true);
      note = await pc.create('one\n\ntwo\n\nthree');
      await pair(pc, phone);
      await until(() => read('Phone', note.path) != null, 'first note');
      await stop(phone);
      phone = await start('Phone', mobile: true, asleep: true, update: update);
    }

    bool isAway() => !phone.sync!.state!.anyConnected;

    test('syncs when it is told to, both ways, and only then', () async {
      await begin();
      final times = <int>[];
      for (var i = 0; i < 20; i++) {
        await pc.create('PC $i');
        await phone.create('Phone $i');
        if (i == 0) await Future<void>.delayed(const Duration(seconds: 3));
        expect(await phone.list(), hasLength(2 * i + 2), reason: 'it sleeps');
        final watch = Stopwatch()..start();
        await phone.sync!.syncOnce();
        times.add(watch.elapsedMilliseconds);
        expect(await phone.list(), hasLength(2 * i + 3), reason: 'the note of the computer is here');
        expect(await pc.list(), hasLength(2 * i + 3), reason: 'and the other one there');
        await state(phone, (_) => isAway(), 'asleep again');
        // The dialog for devices says when the devices last met.
        final seen = phone.sync!.state!.devices.single.seen!;
        expect(DateTime.now().difference(seen), lessThan(const Duration(seconds: 2)));
      }
      times.sort();
      // ignore: avoid_print
      print('20 runs with a new note each way: median ${times[10]} ms, longest ${times.last} ms');
      expect(times[10], lessThan(3000));
    });

    test('gets what the computer joined in the same run', () async {
      await begin();
      for (var i = 0; i < 10; i++) {
        final there = await pc.open(note.path), here = await phone.open(note.path);
        expect(here.content.text, there.content.text);
        await pc.save(there, '${there.content.text}\n\nPC $i');
        await phone.save(here, 'Phone $i\n\n${here.content.text}');
        await phone.sync!.syncOnce();
        final text = read('Phone', note.path)!;
        expect(text, read('PC', note.path));
        expect(text, allOf(contains('PC $i'), contains('Phone $i')));
      }
    });

    test('stays awake if the app is opened meanwhile, and ends when Android says so', () async {
      await begin();
      final run = phone.sync!.syncOnce();
      await phone.sync!.wake();
      await run;
      await Future<void>.delayed(const Duration(seconds: 1));
      await state(phone, (x) => x.anyConnected, 'connected');
      await phone.sync!.syncOnce();
      expect(isAway(), isFalse, reason: 'the open app goes on');

      await stop(phone);
      phone = await start('Phone', mobile: true, asleep: true);
      await stop(pc);
      final watch = Stopwatch()..start();
      final ended = phone.sync!.syncOnce();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await phone.sync!.stopOnce();
      await ended;
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('gives up when the computer is off, and asks no server', () async {
      var asked = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        asked++;
        request.response
          ..statusCode = 404
          ..close();
      });
      await begin(
        update: UpdateSetup(
          home: p.join(home.path, 'updates'),
          platform: 'android_arm64',
          build: 3,
          web: 'http://127.0.0.1:${server.port}/',
        ),
      );
      await phone.sync!.syncOnce();
      await stop(pc);
      final watch = Stopwatch()..start();
      await phone.sync!.syncOnce();
      // ignore: avoid_print
      print('gave up after ${watch.elapsedMilliseconds} ms');
      expect(watch.elapsed, lessThan(const Duration(seconds: 14)));
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(asked, 0);
      await phone.sync!.wake();
      await until(() => asked > 0, 'an open app asks');
    });

    test('has nothing to do without a paired device', () async {
      phone = await start('Phone', mobile: true, asleep: true);
      final watch = Stopwatch()..start();
      await phone.sync!.syncOnce();
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    });
  });

  test('1,000 notes arrive', () async {
    final pc = await start('PC');
    final folder = Directory(p.join(home.path, 'PC'));
    for (var i = 0; i < 1000; i++) {
      File(p.join(folder.path, 'Note $i.md')).writeAsStringSync('# Note $i\n\n${'text $i ' * 200}');
    }
    await pc.refresh();
    final phone = await start('Phone', mobile: true);
    final watch = Stopwatch()..start();
    await pair(pc, phone);
    // 8 s on a quiet PC, twice that next to other tests and a game.
    await until(() async => (await phone.list()).length == 1000, '1,000 notes', seconds: 40);
    await until(
        () async => [pc, phone].every((s) =>
            s.sync!.state!.left == 0 && s.sync!.state!.anyConnected && !s.sync!.state!.comparing),
        'both say that they are in sync');
    // ignore: avoid_print
    print('1,000 notes in ${watch.elapsedMilliseconds} ms');
  }, timeout: const Timeout(Duration(minutes: 1)));
}
