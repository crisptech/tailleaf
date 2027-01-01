import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sodium/sodium_sumo.dart' show SecureKey;
import 'package:tailleaf/sync/peer_session.dart';
import 'package:tailleaf/sync/replica.dart';
import 'package:tailleaf/sync/sync_book.dart';
import 'package:tailleaf/vault/key_file.dart';
import 'package:tailleaf/vault/vault.dart';

/// `sealed_sync_test.dart` runs the same tests on encrypted notes.
bool sealedTests = false;

VaultKeys testKeys() {
  final sodium = loadSodium();
  return VaultKeys(sodium, SecureKey.random(sodium, 32));
}

/// A device without a network: what it says waits in a queue.
class Dev {
  Dev(this.name, this.home) {
    start();
  }

  final String name;
  final Directory home;

  /// Each device has its own.
  late final keys = sealedTests ? testKeys() : null;
  late Vault vault;
  late SyncBook book;
  late Replica replica;
  final sessions = <String, PeerSession>{};

  /// Versions before 0.6.0 say nothing about dates.
  bool isOld = false;

  /// Versions before 0.8.0 say nothing about pictures.
  bool knowsPictures = true;

  void start() {
    final root = Directory(p.join(home.path, 'notes'));
    if (sealedTests) VaultPlace(root: root.path, index: '').sealedFolder.createSync(recursive: true);
    vault = Vault(root, File(p.join(home.path, 'index.db')), keys: keys)..refresh();
    book = SyncBook.open(File(p.join(home.path, 'sync.db')), key: keys?.book);
    replica = Replica(vault, book, announce: (v, from) {
      for (final MapEntry(:key, :value) in sessions.entries) {
        if (key != from) value.push(v);
      }
    });
  }

  void stop() {
    vault.close();
    book.close();
  }

  Map<String, String> files() => {
        for (final note in vault.list()) note.path: utf8.decode(vault.read(note.path)),
      };

  Device get asDevice => Device(
      id: book.me, name: name, mobile: false, key: Uint8List(32), address: '100.64.0.1', port: 1);
}

/// Two devices that hear each other, until [cut].
class Wire {
  Wire(this.a, this.b) {
    PeerSession session(Dev me, Dev other, List<Message> out) => PeerSession(
          me.replica,
          other.asDevice,
          joins: me.book.me.compareTo(other.book.me) < 0,
          send: (message) {
            if (me.isOld && message.values['t'] == 'dates') return;
            if (me.isOld) message.values.remove('dates');
            final isAboutPictures = '${message.values['t']}'.startsWith('picture');
            if (!other.knowsPictures) expect(isAboutPictures, isFalse);
            if (!me.knowsPictures && isAboutPictures) return;
            if (!me.knowsPictures) message.values.remove('pictures');
            out.add(message);
          },
          onPicture: (name) {
            for (final MapEntry(:key, :value) in me.sessions.entries) {
              if (key != other.book.me) value.offerPicture(name);
            }
          },
          onUnclaimed: () => scheduleMicrotask(() {
            for (final session in me.sessions.values) {
              session.askForPictures(me.vault.missingPictures());
            }
          }),
          waits: () => me.sessions.keys.any((id) => id.compareTo(me.book.me) < 0),
        );
    a.sessions[b.book.me] = session(a, b, toB)..start();
    b.sessions[a.book.me] = session(b, a, toA)..start();
  }

  static final log = <String>[];

  final Dev a, b;
  final toA = <Message>[], toB = <Message>[];

  bool step(Random random) {
    final both = [if (toA.isNotEmpty) (a, b, toA), if (toB.isNotEmpty) (b, a, toB)];
    if (both.isEmpty) return false;
    final (to, from, queue) = both[random.nextInt(both.length)];
    final message = queue.removeAt(0);
    final text = '${message.values}';
    log.add('${from.name} ${from.book.me.substring(0, 4)} > ${to.name}: '
        '${text.length > 300 ? text.substring(0, 300) : text}');
    if (log.length > 1000) log.removeRange(0, 900);
    to.sessions[from.book.me]!.receive(message);
    return true;
  }

  void cut() {
    a.sessions.remove(b.book.me)?.close();
    b.sessions.remove(a.book.me)?.close();
    toA.clear();
    toB.clear();
  }
}

/// Lets everything arrive. Fails if the devices go on answering each other.
Future<void> settle(List<Wire> wires, Random random) async {
  var steps = 0;
  for (var quiet = 0; quiet < 3;) {
    await pumpEventQueue(times: 3);
    var any = false;
    for (final wire in wires) {
      while (wire.step(random)) {
        if (++steps > 5000) {
          fail('No end of messages. The last ones:\n${Wire.log.skip(Wire.log.length - 40).join('\n')}');
        }
        any = true;
      }
    }
    for (final wire in wires) {
      if (any) break;
      for (final session in [...wire.a.sessions.values, ...wire.b.sessions.values]) {
        any = any || session.isWaiting;
        session.stopWaiting();
      }
    }
    quiet = any ? 0 : quiet + 1;
  }
}

Future<void> sync(Dev a, Dev b) async {
  final wire = Wire(a, b);
  await settle([wire], Random(1));
  wire.cut();
}

void expectSame(List<Dev> all) {
  for (final d in all.skip(1)) {
    expect(d.files(), all.first.files());
    expect(d.replica.digest(), all.first.replica.digest());
  }
}

void write(Dev d, String path, String text) {
  d.vault.files.write(path, utf8.encode(text));
  d.vault.look(path);
  d.replica.scan();
}
