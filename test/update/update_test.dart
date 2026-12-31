import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tailleaf/sync/peer_session.dart' show Message;
import 'package:tailleaf/update/key.dart';
import 'package:tailleaf/update/update_offer.dart';
import 'package:tailleaf/update/updater.dart';
import 'package:tailleaf/update/version.dart';
import 'package:tailleaf/vault/vault.dart' show VaultException;

import 'maker.dart';

/// Two updaters with a line between them that can break.
class Line {
  Line(this.a, this.b) {
    a.connected(toB);
    b.connected(toA);
  }

  final Updater a, b;
  final said = <Message>[];
  bool broken = false;
  int breakAfter = 1 << 30;

  // The updater knows the other one by the function that sends to it.
  void toB(Message m) {
    if (broken) return;
    said.add(m);
    if (m.values['t'] == 'update-bytes' && breakAfter-- == 0) return cut();
    Future(() => b.receive(toA, m));
  }

  void toA(Message m) {
    if (broken) return;
    said.add(m);
    Future(() => a.receive(toB, m));
  }

  void cut() {
    broken = true;
    a.lost(toB);
    b.lost(toA);
  }
}

void main() {
  final maker = Maker(1), stranger = Maker(2);
  late Directory temp, dist;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('tailleaf-test-');
    dist = Directory(p.join(temp.path, 'dist'));
  });
  tearDown(() => temp.deleteSync(recursive: true));

  final random = Random(3);
  final exe = [for (var i = 0; i < 300000; i++) random.nextInt(256)];
  final apk = [for (var i = 0; i < 1200000; i++) random.nextInt(256)];
  final files = {'windows_x64': ('new.exe', exe), 'android_arm64': ('new.apk', apk)};

  Updater updater(String name, {bool phone = false, int build = 3, bool folder = false}) => Updater(
        UpdateSetup(
          home: p.join(temp.path, name),
          platform: phone ? 'android_arm64' : 'windows_x64',
          build: build,
          folder: folder ? dist.path : null,
          key: maker.key,
        ),
        onChange: () {},
      );

  group('from the server', () {
    late HttpServer server;
    late String web;
    late List<String> asked;
    late int cutAfter;
    var ranges = true;

    /// The server answers this often.
    late int up;
    setUp(() async {
      asked = [];
      cutAfter = 1 << 30;
      ranges = true;
      up = 1 << 30;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      web = 'http://127.0.0.1:${server.port}/releases/';
      server.listen((request) async {
        final range = request.headers.value('range');
        asked.add('${request.uri.path}${range == null ? '' : ' $range'}');
        final answer = request.response;
        final name = request.uri.pathSegments.last;
        final file = File(p.join(dist.path, name));
        final wanted = name == UpdateOffer.fileName ? 'latest/download' : 'download/v0.4.0';
        if (up-- <= 0 || request.uri.path != '/releases/$wanted/$name' || !file.existsSync()) {
          answer.statusCode = 404;
          return answer.close();
        }
        var bytes = file.readAsBytesSync();
        if (range != null && ranges) {
          bytes = bytes.sublist(int.parse(range.substring(6, range.length - 1)));
          answer.statusCode = 206;
        }
        answer.contentLength = bytes.length;
        if (bytes.length <= cutAfter) {
          answer.add(bytes);
          return answer.close();
        }
        // The connection breaks in the middle.
        final socket = await answer.detachSocket();
        socket.add(bytes.sublist(0, cutAfter));
        await socket.flush();
        socket.destroy();
      });
    });
    tearDown(() => server.close(force: true));

    Updater online(String name, {int build = 3, String? at}) => Updater(
          UpdateSetup(
            home: p.join(temp.path, name),
            platform: 'windows_x64',
            build: build,
            key: maker.key,
          ),
          onChange: () {},
        )..web = at ?? web;

    test('a release is found and fetched, with nothing to set up', () async {
      maker.release(dist, 4, files);
      final pc = online('pc');
      await pc.ask();
      expect(pc.state!.version, '0.4.0');
      expect(File(await pc.fetch()).readAsBytesSync(), exe);
      expect(asked, ['/releases/latest/download/Tailleaf.update', '/releases/download/v0.4.0/new.exe']);
      await pc.ask();
      expect(asked, hasLength(2), reason: 'not again within the hour');
    });

    test('it asks at the start by itself, but not before the notes are there', () async {
      final pc = Updater(
        UpdateSetup(
            home: p.join(temp.path, 'pc'), platform: 'windows_x64', build: 3, key: maker.key, web: web),
        onChange: () {},
      );
      maker.release(dist, 4, files);
      await pc.ask();
      expect(asked, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 3100));
      await pc.ask();
      expect(pc.state!.version, '0.4.0');
    });

    test('switched off it asks nobody and offers nothing', () async {
      maker.release(dist, 4, files);
      final pc = online('pc')..web = null;
      await pc.ask();
      expect(asked, isEmpty);
      expect(pc.state, isNull);
      pc.web = web;
      await pc.ask();
      expect(pc.state, isNotNull);
      pc.web = null;
      expect(pc.state, isNull);
    });

    test('a check by hand asks at once, also if it is switched off', () async {
      maker.release(dist, 3, files);
      for (final on in [true, false]) {
        asked.clear();
        maker.release(dist, 3, files);
        final pc = online(on ? 'on' : 'off');
        if (!on) pc.web = null;
        await pc.check(web);
        expect(asked, hasLength(1));
        expect(pc.state, isNull, reason: 'it is the newest');
        await pc.ask();
        expect(asked, hasLength(1), reason: 'the hour starts again, or nobody asks');
        maker.release(dist, 4, files);
        await pc.check(web);
        expect(pc.state!.version, '0.4.0');
        expect(File(await pc.fetch()).readAsBytesSync(), exe);
        // No answer is not the same as no new version, and forgets nothing.
        up = 0;
        await expectLater(pc.check(web), throwsA(isA<VaultException>()));
        expect(pc.state!.version, '0.4.0');
        up = 1 << 30;
        stranger.release(dist, 9, files);
        await expectLater(pc.check(web), throwsA(isA<VaultException>()));
        expect(pc.state!.version, '0.4.0');
      }
    });

    test('the same, an older or a foreign release is not offered', () async {
      for (final (from, build) in [(maker, 3), (maker, 2), (stranger, 9)]) {
        from.release(dist, build, files);
        final pc = online('pc');
        await pc.ask();
        expect(pc.state, isNull, reason: '$build');
      }
      expect(asked, hasLength(3));
    });

    test('no server, no release and a page of something else do no harm', () async {
      final gone = online('pc', at: 'http://127.0.0.1:1/');
      await gone.ask();
      expect(gone.state, isNull);
      final none = online('pc');
      await none.ask();
      expect(none.state, isNull);
      dist.createSync();
      File(p.join(dist.path, UpdateOffer.fileName)).writeAsBytesSync(List.filled(200000, 65));
      final long = online('pc');
      await long.ask();
      expect(long.state, isNull);
    });

    test('a download that keeps breaking goes on by itself', () async {
      maker.release(dist, 4, files);
      final pc = online('pc');
      await pc.ask();
      cutAfter = 90000;
      expect(File(await pc.fetch()).readAsBytesSync(), exe);
      expect(asked.where((a) => a.contains('new.exe')), hasLength(4), reason: '300,000 bytes');
      expect(pc.state!.problem, isNull);
    });

    for (final continues in [true, false]) {
      test('one that gets nowhere is said, and goes on ${continues ? 'later' : 'from the start'}', () async {
        maker.release(dist, 4, files);
        ranges = continues;
        final pc = online('pc');
        await pc.ask();
        cutAfter = 100000;
        up = 2;
        await expectLater(pc.fetch(), throwsA(isA<VaultException>()));
        expect(pc.state!.problem, contains('internet connection'));
        cutAfter = up = 1 << 30;
        expect(File(await pc.fetch()).readAsBytesSync(), exe);
        expect(pc.state!.problem, isNull);
        expect(asked.last, matches(r'new\.exe bytes=[1-9]\d*-$'));
      });
    }

    test('a file that was swapped, cut or made longer is not used', () async {
      for (final wrong in [[...exe]..[5] ^= 1, exe.sublist(1), [...exe, 0]]) {
        maker.release(dist, 4, files);
        final pc = online('pc');
        await pc.ask();
        File(p.join(dist.path, 'new.exe')).writeAsBytesSync(wrong);
        await expectLater(pc.fetch(), throwsA(isA<VaultException>()));
        expect(File(p.join(temp.path, 'pc', 'new.exe')).existsSync(), isFalse);
        File(p.join(dist.path, 'new.exe')).writeAsBytesSync(exe);
        expect(File(await pc.fetch()).readAsBytesSync(), exe, reason: 'and the next try works');
        Directory(p.join(temp.path, 'pc')).deleteSync(recursive: true);
      }
    });

    test('what was fetched stays if the notes are opened again', () async {
      maker.release(dist, 4, files);
      final pc = online('pc');
      await pc.ask();
      final file = File(await pc.fetch());
      UpdateSetup setup(bool clear) => UpdateSetup(
          home: p.join(temp.path, 'pc'), platform: 'windows_x64', build: 3, clear: clear);
      Updater(setup(false), onChange: () {});
      expect(file.existsSync(), isTrue);
      Updater(setup(true), onChange: () {});
      expect(file.existsSync(), isFalse, reason: 'left from the last update');
    });
  });

  test('the version is the same everywhere', () {
    final line = File('pubspec.yaml').readAsLinesSync().firstWhere((l) => l.startsWith('version:'));
    expect(line, 'version: $appVersion+$appBuild');
    expect(updateKey.length, 1024, reason: '4096 bits');
  });

  group('an offer', () {
    test('with the right signature is read', () {
      final offer = UpdateOffer.read(maker.sign(maker.values(4, files)), key: maker.key)!;
      expect((offer.version, offer.build), ('0.4.0', 4));
      expect(offer.files['android_arm64']!.size, apk.length);
    });

    test('that anyone else made or changed is refused', () {
      final values = maker.values(4, files);
      final good = maker.sign(values);
      final lines = good.split('\n');
      final other = maker.values(9, files);
      for (final (why, text) in [
        ('another key', stranger.sign(values)),
        ('other values under the signature', '$other\n${lines[1]}\n'),
        ('no signature', '$values\n\n'),
        ('a signature of zeros', '$values\n${base64Encode(List.filled(128, 0))}\n'),
        ('the block itself', '$values\n${base64Encode(signatureBlock(UpdateOffer.signedPart(values), 128))}\n'),
        ('a longer signature', '$values\n${base64Encode([0, ...base64Decode(lines[1])])}\n'),
        ('more lines', '$good$values\n'),
        ('nothing', ''),
        ('noise', 'a\nb\n'),
      ]) {
        expect(UpdateOffer.read(text, key: maker.key), isNull, reason: why);
      }
      final bytes = base64Decode(lines[1]);
      for (var i = 0; i < bytes.length; i++) {
        final changed = [...bytes]..[i] ^= 1 << (i % 8);
        expect(UpdateOffer.read('$values\n${base64Encode(changed)}\n', key: maker.key), isNull);
      }
    });

    test('cannot name a file outside its folder', () {
      for (final name in ['../new.exe', r'..\new.exe', 'C:new.exe', '/new.exe', '.hidden', '', 'a b']) {
        final text = maker.sign(maker.values(4, {'windows_x64': (name, exe)}));
        expect(UpdateOffer.read(text, key: maker.key), isNull, reason: name);
      }
    });
  });

  group('from the folder', () {
    test('a newer version is offered and fetched', () async {
      maker.release(dist, 4, files);
      final pc = updater('pc', folder: true);
      expect(pc.state, isNull);
      await pc.look();
      expect(pc.state!.version, '0.4.0');
      final path = await pc.fetch();
      expect(File(path).readAsBytesSync(), exe);
      expect(pc.state!.done, isNull);
      expect(await pc.fetch(), path, reason: 'it is here already');
    });

    test('the same or an older version is not offered', () async {
      for (final build in [3, 2]) {
        maker.release(dist, build, files);
        final pc = updater('pc', folder: true);
        await pc.look();
        expect(pc.state, isNull);
        await expectLater(pc.fetch(), throwsA(isA<VaultException>()));
      }
    });

    test('a file that was swapped is not used', () async {
      maker.release(dist, 4, files);
      final pc = updater('pc', folder: true);
      await pc.look();
      File(p.join(dist.path, 'new.exe')).writeAsBytesSync([...exe]..[5] ^= 1);
      await expectLater(pc.fetch(), throwsA(isA<VaultException>()));
      expect(pc.state!.problem, contains('damaged'));
      expect(Directory(p.join(temp.path, 'pc')).listSync(), isEmpty);
      File(p.join(dist.path, 'new.exe')).writeAsBytesSync(exe);
      expect(File(await pc.fetch()).readAsBytesSync(), exe, reason: 'and the next try works');
    });

    test('a version that comes later is noticed, and none without a folder', () async {
      final pc = updater('pc', folder: true);
      await pc.look();
      expect(pc.state, isNull);
      maker.release(dist, 4, files);
      await pc.look();
      expect(pc.state!.version, '0.4.0');
      pc.folder = null;
      await pc.look();
      expect(pc.state, isNull);
    });
  });

  group('from a paired device', () {
    test('the phone gets the Android app', () async {
      maker.release(dist, 4, files);
      final pc = updater('pc', folder: true, build: 4), phone = updater('phone', phone: true);
      await pc.look();
      Line(pc, phone);
      await pumpEventQueue();
      expect(pc.state, isNull);
      expect(phone.state!.version, '0.4.0');
      expect(File(await phone.fetch()).readAsBytesSync(), apk);
    });

    test('also if the version appears while they are connected', () async {
      final pc = updater('pc', folder: true), phone = updater('phone', phone: true);
      Line(pc, phone);
      await pumpEventQueue();
      expect(phone.state, isNull);
      maker.release(dist, 4, files);
      await pc.look();
      await pumpEventQueue();
      expect(phone.state!.version, '0.4.0');
    });

    test('a broken connection is said, and the next one goes on where it stopped', () async {
      maker.release(dist, 4, files);
      final pc = updater('pc', folder: true), phone = updater('phone', phone: true);
      await pc.look();
      final first = Line(pc, phone)..breakAfter = 3;
      await pumpEventQueue();
      await expectLater(phone.fetch(), throwsA(isA<VaultException>()));
      expect(first.broken, isTrue);
      expect(phone.state, isNull, reason: 'nobody has it now');
      final second = Line(pc, phone);
      await pumpEventQueue();
      expect(File(await phone.fetch()).readAsBytesSync(), apk);
      expect(second.said.where((m) => m.values['t'] == 'update-bytes').length, 2, reason: '5 in all');
    });

    test('a device that sends something else gets nothing installed', () async {
      final phone = updater('phone', phone: true);
      void evil(Message m) {
        if (m.values['t'] != 'update-part') return;
        Future(() => phone.receive(evil, (
              values: {...m.values, 't': 'update-bytes'},
              bytes: utf8.encode('x' * 1000),
            )));
      }

      phone
        ..connected(evil)
        ..receive(evil, (values: {'t': 'update', 'offer': stranger.sign(maker.values(9, files))}, bytes: null));
      expect(phone.state, isNull, reason: 'not signed by the maker');
      phone.receive(evil, (values: {'t': 'update', 'offer': maker.sign(maker.values(4, files))}, bytes: null));
      expect(phone.state!.version, '0.4.0', reason: 'a real offer, passed on');
      await expectLater(phone.fetch(), throwsA(isA<VaultException>()));
      expect(Directory(p.join(temp.path, 'phone')).listSync(), isEmpty);
    });

    test('only the files of the offer are given away', () async {
      maker.release(dist, 4, files);
      File(p.join(dist.path, 'secret.txt')).writeAsStringSync('secret');
      final pc = updater('pc', folder: true);
      await pc.look();
      final got = <Message>[];
      pc.connected(got.add);
      got.clear();
      for (final (hash, at) in [
        ('${sha256.convert(utf8.encode('secret'))}', 0),
        ('secret.txt', 0),
        ('${sha256.convert(apk)}', -1),
        ('${sha256.convert(apk)}', apk.length),
      ]) {
        pc.receive(got.add, (values: {'t': 'update-part', 'hash': hash, 'at': at}, bytes: null));
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(got.length, 4);
      expect(got.every((m) => m.bytes == null), isTrue);
    });
  });
}
