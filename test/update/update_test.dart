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
