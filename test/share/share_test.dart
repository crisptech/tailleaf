import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tailleaf/share/sharing.dart';
import 'package:tailleaf/sync/local_network.dart';
import 'package:tailleaf/vault/key_file.dart';
import 'package:tailleaf/vault/vault.dart';
import 'package:tailleaf/vault/vault_service.dart';

import '../sync/apps.dart';

typedef Answer = ({int status, String body, HttpHeaders headers});

/// A browser that keeps one key.
class Browser {
  final _client = HttpClient()..autoUncompress = true;
  String? cookie;

  Future<Answer> ask(String address,
      {String method = 'GET', String? body, Map<String, String> headers = const {}}) async {
    final request = await _client.openUrl(method, Uri.parse(address));
    request.followRedirects = false;
    if (cookie != null) request.headers.set('Cookie', 'other=1; $cookie');
    headers.forEach(request.headers.set);
    if (body != null) {
      request.headers.contentType = ContentType('application', 'x-www-form-urlencoded');
      request.write(body);
    }
    final response = await request.close();
    final set = response.headers['set-cookie']?.single;
    if (set != null) cookie = set.split(';').first;
    final bytes = await response.fold(BytesBuilder(), (all, part) => all..add(part));
    return (
      status: response.statusCode,
      body: utf8.decode(bytes.takeBytes(), allowMalformed: true),
      headers: response.headers,
    );
  }

  Future<Answer> enter(String home, String code) =>
      ask('$home/open', method: 'POST', body: 'code=${Uri.encodeQueryComponent(code)}');

  void close() => _client.close(force: true);
}

/// What other people get to see of the notes, and what not.
void main() {
  final apps = Apps();
  final browsers = <Browser>[];
  setUp(apps.setUp);
  tearDown(() async {
    for (final b in browsers) {
      b.close();
    }
    browsers.clear();
    await apps.tearDown();
  });

  Browser browser() {
    final b = Browser();
    browsers.add(b);
    return b;
  }

  Future<String> write(VaultService on, String text) async =>
      (await on.nameAfterTitle(await on.create(text))).path;

  Future<(Browser, String)> invite(VaultService pc, String name, String path) async {
    final sharing = await pc.sync!.share(ShareStep.add, name: name, path: path);
    final home = sharing.links.single.address, b = browser();
    final answer =
        await b.enter(home, sharing.people.firstWhere((p) => p.name == name).code!.toLowerCase());
    expect(answer.status, 303);
    return (b, home);
  }

  String idOf(Sharing s, String name) => s.people.firstWhere((p) => p.name == name).id;

  test('each person reads what was picked for them, and nothing else', () async {
    final pc = await apps.start('PC');
    final secret = await write(pc, 'Secret\n\nhidden words');
    final plan = await write(pc, 'Plan\n\nMeet **here** [[Secret]] [[Other]]');
    final other = await write(pc, 'Other\n\nother words');
    final (sam, home) = await invite(pc, 'Sam', plan);
    final (kim, _) = await invite(pc, 'Kim', other);

    final list = await sam.ask('$home/');
    expect(list.body, contains('Plan'));
    expect(list.body, isNot(contains('hidden')));
    expect(list.body, isNot(contains('other words')));
    final at = RegExp('/n/[0-9a-f]{16}');
    String noteIn(Answer a) => at.firstMatch(a.body.replaceAll('&#47;', '/'))![0]!;
    final plans = '$home${noteIn(list)}';
    final page = await sam.ask(plans);
    expect(page.body, contains('<strong>here</strong>'));
    expect(page.body, isNot(contains('<a href="&#47;n')), reason: 'none of the links may be read');

    // What is not theirs looks like what does not exist.
    final others = '$home${noteIn(await kim.ask('$home/'))}';
    expect((await kim.ask(others)).status, 200);
    final nothing = await sam.ask('$home/n/0123456789abcdef');
    expect(nothing.status, 404);
    final stranger = browser();
    for (final (who, where) in [
      (sam, others), (kim, plans), (stranger, plans), (stranger, others), //
      for (final path in [
        '/$secret', '/Secret.md', '/../$secret', '/n/..%2f..%2fSecret.md', '/%2e%2e/Secret.md',
        '/n/', '/p/x', '/sync.db', '/.trash', '/open', '//', '/n/0123456789ABCDEF',
      ])
        (sam, '$home$path'),
    ]) {
      final answer = await who.ask(where);
      expect((answer.status, answer.body), (404, nothing.body), reason: where);
    }
    for (final method in ['PUT', 'DELETE', 'POST', 'PATCH', 'OPTIONS', 'PROPFIND']) {
      expect((await sam.ask(plans, method: method)).status, 404, reason: method);
    }
    expect((await stranger.ask('$home/')).body, contains('Type the code'));

    // A second note for Sam makes the link in the first one work.
    final before = await pc.sync!.share(ShareStep.look, path: other);
    await pc.sync!.share(ShareStep.allow, person: idOf(before, 'Sam'), path: other);
    final linked = await sam.ask(plans);
    expect(linked.body, contains('<a href="&#47;n'));
    expect('/n/'.allMatches(linked.body.replaceAll('&#47;', '/')), hasLength(1));
    await pc.sync!.share(ShareStep.deny, person: idOf(before, 'Sam'), path: other);
    expect((await sam.ask(plans)).body, isNot(contains('<a href="&#47;n')));

    // Gone at once.
    await pc.sync!.share(ShareStep.remove, person: idOf(before, 'Sam'));
    expect((await sam.ask(plans)).status, 404);
    expect((await sam.ask('$home/')).body, contains('Type the code'));
    expect((await kim.ask(others)).status, 200);
    await pc.delete(other);
    await expectLater(kim.ask(others), throwsA(isA<IOException>()),
        reason: 'nothing is shared any more, so nothing listens');
  });

  test('a code works once, and wrong ones are slowed down', () async {
    final pc = await apps.start('PC');
    final plan = await write(pc, 'Plan\n\ntext');
    final sharing = await pc.sync!.share(ShareStep.add, name: 'Sam', path: plan);
    final home = sharing.links.single.address, code = sharing.people.single.code!;
    expect(code, matches(r'^[0-9A-Z]{4}-[0-9A-Z]{4}$'));
    final sam = browser(), thief = browser();

    // A messenger that loads the link for a preview does not use it up.
    for (var i = 0; i < 3; i++) {
      final preview = await browser().ask('$home/open/$code');
      expect(preview.body, contains(code));
      expect(preview.headers['set-cookie'], isNull);
    }
    final answer = await sam.enter(home, code);
    expect(answer.status, 303);
    expect(answer.headers.value('location'), startsWith('/n/'));
    final cookie = answer.headers.value('set-cookie')!;
    expect(cookie, allOf(contains('HttpOnly'), contains('SameSite=Lax')));
    expect((await thief.enter(home, code)).status, 403);
    expect((await sam.ask('$home/open/$code')).status, 303, reason: 'the link is a bookmark');

    // The key itself is not on the disk.
    final key = sam.cookie!.split('=').last;
    for (final file in apps.home.listSync(recursive: true).whereType<File>()) {
      if (file.path.contains('sync.db')) {
        expect(latin1.decode(file.readAsBytesSync()), isNot(contains(key)));
      }
    }

    final again = await pc.sync!
        .share(ShareStep.code, person: sharing.people.single.id, path: plan);
    var refused = 0;
    for (var i = 0; i < 12; i++) {
      refused += (await thief.enter(home, 'WRONG${i + 100}')).status == 429 ? 1 : 0;
    }
    expect(refused, greaterThan(2));
    expect((await thief.enter(home, again.people.single.code!)).status, 429);
    expect((await sam.ask('$home/')).status, 200, reason: 'who is in stays in');
  });

  test('an open page follows, and asks for little', () async {
    final pc = await apps.start('PC');
    final plan = await write(pc, 'Plan\n\nfirst');
    final (sam, home) = await invite(pc, 'Sam', plan);
    final id = RegExp('/n/[0-9a-f]{16}')
        .firstMatch((await sam.ask('$home/')).body.replaceAll('&#47;', '/'))![0]!;
    final first = await sam.ask('$home$id');
    final mark = first.headers.value('etag')!;
    final same = await sam.ask('$home$id', headers: {'If-None-Match': mark});
    expect((same.status, same.body), (304, ''));
    await pc.save(await pc.open(plan), 'Plan\n\nsecond');
    final next = await sam.ask('$home$id', headers: {'If-None-Match': mark});
    expect(next.status, 200);
    expect(next.body, contains('second'));
    final csp = next.headers.value('content-security-policy')!;
    expect(csp, contains("default-src 'none'"));
    expect(csp, isNot(contains('unsafe')));
    for (final file in ['page.css', 'page.js']) {
      expect((await browser().ask('$home/$file')).status, 200);
    }
  });

  test('pictures come only with a note that shows them', () async {
    final pc = await apps.start('PC');
    final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwAD'
        'hgGAWjR9awAAAABJRU5ErkJggg==');
    final line = await pc.addPicture(png);
    final shown = await write(pc, 'Shown\n\n$line'), bare = await write(pc, 'Bare\n\ntext');
    final (sam, home) = await invite(pc, 'Sam', shown);
    final (kim, _) = await invite(pc, 'Kim', bare);
    String first(Answer a, String what) =>
        RegExp('/$what/[0-9a-f]{16}[^"]*').firstMatch(a.body.replaceAll('&#47;', '/'))![0]!;
    final note = first(await sam.ask('$home/'), 'n');
    final picture = first(await sam.ask('$home$note'), 'p');
    final answer = await sam.ask('$home$picture');
    expect((answer.status, answer.headers.contentType?.mimeType), (200, 'image/png'));
    expect((await kim.ask('$home$picture')).status, 404);
    final bares = first(await kim.ask('$home/'), 'n');
    expect((await kim.ask('$home${bares.replaceFirst('/n/', '/p/')}/${picture.split('/').last}')).status,
        404);
  });

  test('people, notes and browsers stay through a restart and encryption', () async {
    var pc = await apps.start('PC');
    final plan = await write(pc, 'Plan\n\ntext');
    final (sam, home) = await invite(pc, 'Sam', plan);
    await pc.sync!.share(ShareStep.code, person: (await pc.sync!.share(ShareStep.look)).people.single.id);
    final code = (await pc.sync!.share(ShareStep.look)).people.single.code;
    Future<void> same(String when) async {
      await apps.until(() async {
        try {
          return (await sam.ask('$home/')).body.contains('Plan');
        } on IOException {
          return false;
        }
      }, when);
      final person = (await pc.sync!.share(ShareStep.look)).people.single;
      expect((person.name, person.code, person.browsers, person.notes.single.title),
          ('Sam', code, 1, 'Plan'));
    }

    await same('before');
    await apps.stop(pc);
    pc = await apps.start('PC');
    await same('after a restart');
    await apps.stop(pc);
    final place = VaultPlace(
        root: '${apps.home.path}/PC',
        index: '${apps.home.path}/PC.db',
        book: '${apps.home.path}/PC-sync.db');
    await VaultService.encrypt(place, 'a long passphrase');
    await expectLater(sam.ask('$home/'), throwsA(isA<IOException>()), reason: 'locked');
    pc = await apps.start('PC', secret: 'a long passphrase');
    await same('encrypted');
    await apps.stop(pc);
    await VaultService.decrypt(place, 'a long passphrase');
    pc = await apps.start('PC');
    await same('not encrypted any more');
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('a phone shares through the computer', () async {
    final pc = await apps.start('PC');
    final phone = await apps.start('Phone', mobile: true);
    final plan = await write(phone, 'Plan\n\nfrom the phone');
    await expectLater(phone.sync!.share(ShareStep.look), throwsA(isA<VaultException>()));
    await apps.pair(pc, phone);
    await apps.until(() => apps.read('PC', plan) != null, 'arrived');
    final sharing = await phone.sync!.share(ShareStep.add, name: 'Sam', path: plan);
    expect(sharing.note, sharing.people.single.notes.single.id);
    final sam = browser(), home = sharing.links.single.address;
    await sam.enter(home, sharing.people.single.code!);
    expect((await sam.ask('$home/')).body, contains('from the phone'));
    await apps.state(phone, (s) => s.shared.contains(plan), 'the phone shows it');
    await apps.state(pc, (s) => s.shared.contains(plan), 'the computer shows it');
    await expectLater(phone.sync!.share(ShareStep.add, name: 'sam'),
        throwsA(isA<VaultException>().having((e) => e.message, 'message', contains('already'))));
    await phone.sync!.share(ShareStep.remove, person: sharing.people.single.id);
    await apps.state(phone, (s) => s.shared.isEmpty, 'over');
    await expectLater(sam.ask('$home/'), throwsA(isA<IOException>()));
    final free = await ServerSocket.bind('127.0.0.1', Uri.parse(home).port);
    await free.close();
    // Nobody of these people is a device.
    expect(pc.sync!.state!.devices.single.name, 'Phone');
  });

  test('at home it lets in only who is in the same network', () async {
    final pc = await apps.start('PC', address: '');
    final plan = await write(pc, 'Plan\n\ntext');
    expect((await pc.sync!.share(ShareStep.look)).links, isEmpty);
    await apps.state(pc, (s) => s.looksAround, 'wants to know the networks');
    await pc.sync!.setNetworks([
      const LocalNetwork(id: 'home', name: 'Home', address: '127.0.0.1', prefix: 29),
    ]);
    final shut = await pc.sync!.share(ShareStep.add, name: 'Sam', path: plan);
    expect(shut.links, isEmpty, reason: 'the owner did not allow this network');
    await pc.sync!.useNetwork(true);
    final open = await pc.sync!.share(ShareStep.look);
    expect(open.links.single.isLocal, isTrue);
    final to = Uri.parse(open.links.single.address);
    Future<String> from(String address) async {
      try {
        final socket = await Socket.connect(to.host, to.port, sourceAddress: address);
        socket.write('GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n');
        final text = await utf8.decodeStream(socket).timeout(const Duration(seconds: 3));
        socket.destroy();
        return text;
      } on SocketException {
        return '';
      }
    }

    expect(await from('127.0.0.2'), contains('200 OK'));
    expect(await from('127.0.0.77'), isEmpty);
    await pc.sync!.useNetwork(false);
    await apps.until(() async => await from('127.0.0.2') == '', 'closed');
  });

  test('200 connections and nonsense do not disturb the owner', () async {
    final pc = await apps.start('PC');
    final plan = await write(pc, 'Plan\n\n${'many words ' * 9000}');
    final (sam, home) = await invite(pc, 'Sam', plan);
    final to = Uri.parse(home), random = Random(3);
    final sockets = <Socket>[];
    for (var i = 0; i < 200; i++) {
      try {
        final socket = await Socket.connect(to.host, to.port);
        socket.listen((_) {}, onError: (_) {});
        socket.done.ignore();
        sockets.add(socket);
        switch (i % 4) {
          case 0:
            socket.write('GET / HTTP/1.1\r\nHost: x\r\nX: ');
          case 1:
            socket.add([for (var j = 0; j < 4000; j++) random.nextInt(256)]);
          case 2:
            socket.write('POST /open HTTP/1.1\r\nHost: x\r\nContent-Length: 999999999\r\n\r\n');
            socket.write('code=' * 50000);
          default:
            socket.write('GET /${'a' * 200000} HTTP/1.1\r\n');
        }
      } on SocketException {
        // Turned away.
      }
    }
    final times = <int>[];
    var note = await pc.open(plan);
    for (var i = 0; i < 20; i++) {
      final watch = Stopwatch()..start();
      note = (await pc.save(note, 'Plan\n\nchange $i')).note;
      times.add(watch.elapsedMilliseconds);
    }
    times.sort();
    // ignore: avoid_print
    print('saving meanwhile: ${times[10]} ms, longest ${times.last}');
    expect(times.last, lessThan(1000));
    for (final socket in sockets) {
      socket.destroy();
    }
    await apps.until(() async {
      try {
        return (await sam.ask('$home/')).body.contains('change 19');
      } on IOException {
        return false;
      }
    }, 'everything works again', seconds: 25);
  }, timeout: const Timeout(Duration(minutes: 1)));
}
