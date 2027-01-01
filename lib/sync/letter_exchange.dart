import 'dart:math';
import 'dart:typed_data';

import '../vault/boxes.dart';
import '../vault/key_file.dart';
import 'letters.dart';

/// Exchanges the letters of all boxes with one connected device. Neither side needs to
/// be able to read them.
///
/// Both begin with a short code for each box. Where it differs they send lists of what
/// they have, and ask for what they lack. Nothing here reaches the screen: how many
/// letters there are would say that there is something to hide.
class LetterExchange {
  LetterExchange(this.store, {required this.say, required this.pump, required this.onLetters});

  final LetterStore store;
  final void Function(String type, Map<String, Object?> values, [Uint8List? bytes]) say;

  /// Called when [sendNext] has something to do.
  final void Function() pump;

  /// Called with each box that got letters or another key.
  final void Function(String box) onLetters;

  static const _partLength = 256 << 10;

  /// Older versions would never answer.
  bool _known = false;

  /// The other device said what it has.
  bool _heard = false;

  final _out = <(String, LetterName)>[];
  ({String box, LetterName name, Uint8List bytes, int at})? _part;

  /// What was asked for, with the parts that are here.
  final _in = <String, BytesBuilder>{};

  bool get hasMore => _out.isNotEmpty;

  /// Nothing is on its way, and both know what the other one has.
  bool get isDone => !_known || _heard && _out.isEmpty && _in.isEmpty;

  /// The other device began, and says whether it [knows] letters.
  void met({required bool knows}) {
    _known = knows;
    if (knows) _tell();
  }

  /// Letters were written or came in on this device.
  void changed() {
    if (_known) _tell();
  }

  void close() {
    _known = false;
    _out.clear();
    _in.clear();
    _part = null;
  }

  void _tell() => say('letters', {
        'boxes': {
          for (final box in store.boxes.all()) box: [store.boxes.key(box)?.id, store.digest(box)],
        },
      });

  /// With [asks] the other device answers with its own list if it has more.
  void _list(String box, {required bool asks}) => say('letter-list', {
        'box': box,
        if (asks) 'asks': true,
        'key': store.boxes.key(box)?.toJson(),
        'all': [for (final name in store.all(box).values) '$name'],
      });

  void sendNext() {
    final (box, name) = _out.first;
    var part = _part;
    if (part == null || part.box != box || part.name != name) {
      final bytes = store.read(box, name);
      if (bytes == null) {
        // A newer one came, which the other device is told about as well.
        _out.removeAt(0);
        return say('letter-none', {'box': box, 'name': '$name'});
      }
      part = (box: box, name: name, bytes: bytes, at: 0);
    }
    final (:bytes, :at, box: _, name: _) = part;
    final end = min(at + _partLength, bytes.length);
    say('letter', {'box': box, 'name': '$name', 'at': at, 'of': bytes.length},
        Uint8List.sublistView(bytes, at, end));
    if (end < bytes.length) {
      _part = (box: box, name: name, bytes: bytes, at: end);
    } else {
      _part = null;
      _out.removeAt(0);
    }
  }

  void receive(Map<String, Object?> values, Uint8List? bytes) {
    switch (values['t']) {
      case 'letters':
        _heard = true;
        final theirs = values['boxes']! as Map;
        for (final box in {...theirs.keys.cast<String>(), ...store.boxes.all()}) {
          if (!Boxes.isId(box)) continue;
          final [Object? key, Object? digest] = (theirs[box] as List?) ?? const [null, null];
          if (key != store.boxes.key(box)?.id || digest != store.digest(box)) {
            _list(box, asks: true);
          }
        }
      case 'letter-list':
        final box = values['box']! as String;
        if (!Boxes.isId(box)) return;
        if (values['key'] case final key? when store.putKey(box, key)) onLetters(box);
        // Without its key nothing proves that a letter belongs to the box.
        final mineKey = store.boxes.key(box);
        if (mineKey == null) return;
        final mine = store.all(box);
        final ask = <String>[], theirs = <String, int>{};
        for (final text in (values['all']! as List).cast<String>()) {
          final name = LetterName.parse(text);
          if (name == null) continue;
          theirs[name.place] = name.number;
          if ((mine[name.place]?.number ?? 0) >= name.number) continue;
          if (_in.containsKey('$box/$name')) continue;
          _in['$box/$name'] = BytesBuilder(copy: false);
          ask.add('$name');
        }
        if (ask.isNotEmpty) say('letter-want', {'box': box, 'names': ask});
        if (values['asks'] == true &&
            (KeyFile.from(values['key'])?.id != mineKey.id ||
                mine.values.any((name) => name.number > (theirs[name.place] ?? 0)))) {
          _list(box, asks: false);
        }
      case 'letter-want':
        final box = values['box']! as String;
        if (!Boxes.isId(box)) return;
        for (final text in (values['names']! as List).cast<String>()) {
          if (LetterName.parse(text) case final name?) _out.add((box, name));
        }
        pump();
      case 'letter-none':
        _in.remove('${values['box']}/${values['name']}');
      case 'letter':
        _gotPart(values, bytes ?? Uint8List(0));
    }
  }

  void _gotPart(Map<String, Object?> values, Uint8List bytes) {
    final box = values['box']! as String, text = values['name']! as String;
    final at = values['at']! as int, of = values['of']! as int;
    // Only what was asked for.
    final here = _in['$box/$text'];
    if (here == null) return;
    if (at != here.length || of > LetterStore.largest || at + bytes.length > of || bytes.isEmpty) {
      _in.remove('$box/$text');
      return;
    }
    here.add(bytes);
    if (here.length < of) return;
    _in.remove('$box/$text');
    if (store.put(box, LetterName.parse(text)!, here.takeBytes())) onLetters(box);
  }
}
