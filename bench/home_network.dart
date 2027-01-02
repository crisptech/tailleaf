/// The network without Tailscale against the one with it, and the page with shared notes.
///
///   dart run bench/home_network.dart ROUNDS [OUT]
///
/// Two complete apps without screens on this computer, over its loopback. Each round makes
/// both kinds of pairs in turns, so that whatever else the computer does hits both.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:tailleaf/share/sharing.dart';
import 'package:tailleaf/sync/local_network.dart';
import 'package:tailleaf/sync/sync_engine.dart';
import 'package:tailleaf/vault/vault_service.dart';

const _notes = 1000, _edits = 30;

Future<void> main(List<String> args) async {
  final results = <Map<String, Object>>[];
  for (var round = 0; round < int.parse(args[0]); round++) {
    for (final home in round.isEven ? [true, false] : [false, true]) {
      results.add(await _round(home, round));
      // ignore: avoid_print
      print(results.last);
    }
  }
  if (args.length > 1) {
    File(args[1]).writeAsStringSync('${results.map(jsonEncode).join('\n')}\n');
  }
  exit(0);
}

Future<Map<String, Object>> _round(bool home, int round) async {
  final root = Directory.systemTemp.createTempSync('tailleaf-bench-');
  final random = Random(round);
  final words = [for (var i = 0; i < 400; i++) String.fromCharCodes([for (var j = random.nextInt(7) + 2; j > 0; j--) 97 + random.nextInt(26)])];
  String text(int length) {
    final out = StringBuffer();
    while (out.length < length) {
      out.write(random.nextInt(12) == 0 ? '\n\n' : '${words[random.nextInt(400)]} ');
    }
    return '$out';
  }

  final pcNotes = Directory(p.join(root.path, 'PC'))..createSync();
  for (var i = 0; i < _notes; i++) {
    File(p.join(pcNotes.path, 'Note $i.md')).writeAsStringSync('# Note $i\n\n${text(300 + random.nextInt(3000))}');
  }
  Future<VaultService> start(String name, {required bool mobile}) async {
    final service = await VaultService.start(
      root: p.join(root.path, name),
      indexFile: p.join(root.path, '$name.db'),
      sync: SyncSetup(
        bookFile: p.join(root.path, '$name-sync.db'),
        name: name,
        mobile: mobile,
        address: home ? '' : '127.0.0.1',
        local: home
            ? LocalNetwork(
                id: 'home', name: 'Home', address: mobile ? '127.0.0.2' : '127.0.0.1', prefix: 8)
            : null,
      ),
    );
    await service.refresh();
    await _until(() => service.sync!.state != null);
    if (home) await service.sync!.useNetwork(true);
    await service.sync!.openPairing();
    return service;
  }

  final pc = await start('PC', mobile: false), phone = await start('Phone', mobile: true);
  await pc.sync!.showCode();
  await _until(() => pc.sync!.state!.code != null);
  await phone.sync!.enterCode(pc.sync!.state!.code!);
  final watch = Stopwatch()..start();
  final phoneNotes = Directory(p.join(root.path, 'Phone'));
  await _until(() => phoneNotes.listSync().where((f) => f.path.endsWith('.md')).length == _notes);
  final first = watch.elapsedMilliseconds;
  await _until(() => pc.sync!.state!.left == 0 && phone.sync!.state!.left == 0);

  final delays = <int>[];
  for (var i = 0; i < _edits; i++) {
    final note = await pc.open('Note ${i * 7}.md');
    final file = File(p.join(phoneNotes.path, note.path));
    watch.reset();
    await pc.save(note, '${note.content.text}\nedit $i');
    await _until(() {
      try {
        return file.readAsStringSync().endsWith('edit $i');
      } on FileSystemException {
        return false;
      }
    });
    delays.add(watch.elapsedMicroseconds ~/ 100);
  }
  delays.sort();

  final pages = <int>[];
  final large = await pc.nameAfterTitle(await pc.create('# Large\n\n${text(100 << 10)}'));
  final sharing = await pc.sync!.share(ShareStep.add, name: 'Sam', path: large.path);
  final client = HttpClient();
  final to = sharing.links.first.address;
  final enter = await client.postUrl(Uri.parse('$to/open'));
  enter
    ..followRedirects = false
    ..headers.contentType = ContentType('application', 'x-www-form-urlencoded')
    ..write('code=${sharing.people.single.code}');
  final entered = await enter.close();
  await entered.drain<void>();
  for (var i = 0; i < 30; i++) {
    watch.reset();
    final get = await client.getUrl(Uri.parse('$to${entered.headers.value('location')}'));
    get.headers.set('Cookie', entered.headers.value('set-cookie')!.split(';').first);
    final length = (await (await get.close()).transform(utf8.decoder).join()).length;
    if (length < 100 << 10) throw StateError('That was not the page');
    pages.add(watch.elapsedMicroseconds ~/ 100);
  }
  pages.sort();
  client.close(force: true);
  await phone.stop();
  await pc.stop();
  root.deleteSync(recursive: true);
  return {
    'network': home ? 'home' : 'tailscale',
    'round': round,
    'first_sync_ms': first,
    'edit_median_ms': delays[_edits ~/ 2] / 10,
    'edit_95_ms': delays[(_edits * 0.95).ceil() - 1] / 10,
    'page_median_ms': pages[15] / 10,
    'page_longest_ms': pages.last / 10,
  };
}

Future<void> _until(bool Function() done) async {
  final watch = Stopwatch()..start();
  while (!done()) {
    if (watch.elapsed > const Duration(seconds: 60)) throw StateError('Waited too long');
    await Future<void>.delayed(const Duration(milliseconds: 4));
  }
}
