import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sodium/sodium_sumo.dart' show SecureKey;
import 'package:tailleaf/sync/letter_exchange.dart';
import 'package:tailleaf/sync/letters.dart';
import 'package:tailleaf/vault/boxes.dart';
import 'package:tailleaf/vault/key_file.dart';
import 'package:tailleaf/vault/vault.dart';

const word = 'red lamp';
const pin = '482913';

/// So that a test does not wait for what makes guessing slow.
void fastKeys() {
  final (key, name) = (KeyFile.memory, Boxes.wordMemory);
  KeyFile.memory = Boxes.wordMemory = 64 << 10;
  addTearDown(() {
    KeyFile.memory = key;
    Boxes.wordMemory = name;
  });
}

/// A device with a private folder that is open or locked. Nothing but letters
/// connects it to others.
class BoxDev {
  BoxDev(this.name, this.home, {this.mobile = false});

  final String name;
  final Directory home;
  final bool mobile;

  /// The app's own. What a locked device knows is only this.
  late LetterStore store = LetterStore(home);
  Letters? open;
  final exchanges = <BoxDev, LetterExchange>{};

  /// Added to the time of this device.
  Duration later = Duration.zero;

  void unlock(String box, [String secret = pin]) {
    final data = store.boxes.key(box)!.unlock(store.sodium, secret);
    unlockWith(box, data);
    data.dispose();
  }

  void unlockWith(String box, SecureKey data) {
    final place = store.boxes.place(box);
    place.sealedFolder.createSync(recursive: true);
    final vault = Vault(Directory(place.root), File(VaultPlace.sealed(place.index)),
        keys: VaultKeys(store.sodium, data))
      ..refresh();
    open = Letters(
      vault,
      store,
      box,
      LetterKeys(store.sodium, data),
      name: name,
      mobile: mobile,
      onWritten: tell,
      now: () => DateTime.now().add(later),
    );
  }

  void lock() {
    open?.close();
    open?.vault.close();
    open = null;
  }

  void tell([BoxDev? from]) {
    for (final MapEntry(:key, :value) in exchanges.entries) {
      if (key != from) value.changed();
    }
  }

  Map<String, String> files() => {
        for (final note in open!.vault.list())
          note.path: utf8.decode(open!.vault.read(note.path)),
      };

  void write(String path, String text) {
    open!.vault.files.write(path, utf8.encode(text));
    open!.vault.look(path);
    open!.scan();
  }
}

typedef _Said = (Map<String, Object?>, Uint8List?);

/// Two devices that carry each other's letters, until [cut].
class LetterWire {
  LetterWire(this.a, this.b) {
    LetterExchange exchange(BoxDev me, BoxDev other, List<_Said> out) {
      late final LetterExchange it;
      return it = LetterExchange(
        me.store,
        say: (type, values, [bytes]) {
          final text = jsonEncode({'t': type, ...values});
          out.add((jsonDecode(text) as Map<String, Object?>, bytes));
          seen.add(text);
        },
        pump: () {
          while (it.hasMore) {
            it.sendNext();
          }
        },
        onLetters: (box) {
          me.open?.read();
          me.tell(other);
        },
      );
    }

    a.exchanges[b] = exchange(a, b, toB);
    b.exchanges[a] = exchange(b, a, toA);
    a.exchanges[b]!.met(knows: true);
    b.exchanges[a]!.met(knows: true);
  }

  /// Everything that was said, without the letters themselves.
  static final seen = <String>[];

  final BoxDev a, b;
  final toA = <_Said>[], toB = <_Said>[];

  bool step(Random random) {
    final both = [if (toA.isNotEmpty) (a, b, toA), if (toB.isNotEmpty) (b, a, toB)];
    if (both.isEmpty) return false;
    final (to, from, queue) = both[random.nextInt(both.length)];
    final (values, bytes) = queue.removeAt(0);
    to.exchanges[from]!.receive(values, bytes);
    return true;
  }

  void cut() {
    a.exchanges.remove(b)?.close();
    b.exchanges.remove(a)?.close();
    toA.clear();
    toB.clear();
  }
}

/// Lets everything arrive. Fails if the devices go on answering each other.
void carryAll(List<LetterWire> wires, Random random) {
  for (var steps = 0;; steps++) {
    final busy = [for (final w in wires) if (w.toA.isNotEmpty || w.toB.isNotEmpty) w];
    if (busy.isEmpty) break;
    if (steps > 20000) fail('No end of messages.');
    busy[random.nextInt(busy.length)].step(random);
  }
  for (final wire in wires) {
    expect(wire.a.exchanges[wire.b]!.isDone, isTrue);
    expect(wire.b.exchanges[wire.a]!.isDone, isTrue);
  }
}

void carry(BoxDev a, BoxDev b) {
  final wire = LetterWire(a, b);
  carryAll([wire], Random(1));
  wire.cut();
}

List<BoxDev> boxDevices(int count, {bool Function(int i)? mobile}) {
  final home = Directory.systemTemp.createTempSync('tailleaf-test-');
  final all = [
    for (var i = 0; i < count; i++)
      BoxDev('D$i', Directory(p.join(home.path, 'D$i'))..createSync(),
          mobile: mobile?.call(i) ?? false),
  ];
  addTearDown(() {
    for (final d in all) {
      d.lock();
    }
    home.deleteSync(recursive: true);
  });
  return all;
}
