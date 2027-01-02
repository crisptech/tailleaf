import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../vault/picture_name.dart';
import '../vault/pictures.dart';
import '../vault/vault.dart';
import 'letter_exchange.dart';
import 'letters.dart';
import 'replica.dart';
import 'sync_book.dart';
import 'version.dart';

/// A message between two devices: a few values, and maybe the text of a note.
typedef Message = ({Map<String, Object?> values, Uint8List? bytes});

/// Exchanges notes with one connected device, whatever carries the messages.
///
/// Both begin with a short code for each part of their notes. For the parts that
/// differ they send lists of versions, then ask for what they lack. From then on
/// every new version is sent at once.
///
/// Pictures follow their notes, in parts and only while no note waits. They never
/// change, so a device just asks for those that its notes show and that it lacks.
class PeerSession {
  PeerSession(
    this.replica,
    this.device, {
    required this.joins,
    required this.send,
    this.room,
    this.waits,
    this.onNotes,
    this.onPicture,
    this.onUnclaimed,
    this.onProgress,
    this.onMet,
    this.onShare,
    this.onShared,
    LetterStore? letters,
    void Function(String box)? onLetters,
  }) {
    if (letters == null) return;
    this.letters = LetterExchange(
      letters,
      say: _say,
      pump: _pump,
      onLetters: (box) {
        _takeMoved();
        onLetters?.call(box);
      },
    );
  }

  /// The letters of private folders. Null in tests that have none.
  LetterExchange? letters;

  /// Notes that went into a private folder on the other device, and whose letters are
  /// not here yet. Until then this device has the only copy that it can be sure of.
  final _moved = <String, NoteVersion>{};

  void _takeMoved() {
    for (final version in [..._moved.values]) {
      if (letters!.store.hasMoved(version.letter!)) {
        _moved.remove(version.id);
        _take(version, null);
      }
    }
  }

  /// Nothing waits to be sent or to arrive, whether the screen says so or not.
  bool get isIdle => left == 0 && (letters?.isDone ?? true);

  final Replica replica;
  final Device device;

  /// Whether this device is the one that joins changes made on both.
  final bool joins;
  final void Function(Message message) send;

  /// Completes when the connection can take more.
  final Future<void> Function()? room;

  /// True while a device is connected that joins changes before this one does.
  ///
  /// With three devices, two could otherwise go on joining each other's results
  /// for ever. So the others wait a moment for what the first one makes of it.
  final bool Function()? waits;

  /// Notes on this device changed.
  final void Function()? onNotes;

  /// A picture arrived.
  final void Function(PictureName name)? onPicture;

  /// This session will not get pictures that it had asked for. Another one may.
  final void Function()? onUnclaimed;
  final void Function()? onProgress;

  /// The other device said what it knows. True if it can stay connected to a phone
  /// whose app is closed.
  final void Function(bool stays)? onMet;

  /// A phone wants to share notes, which only a computer can. Gives the answer.
  final Future<Map<String, Object?>> Function(Map<String, Object?> question)? onShare;

  /// The computer said which notes others can read.
  final void Function()? onShared;

  /// Whether the other device is a computer that can share notes.
  bool canShare = false;

  /// The ids of the notes that it shares.
  Set<String> shared = const {};

  void tellShared(Set<String> notes) => _say('shared', {'notes': [...notes]});

  final _asked = <int, Completer<Map<String, Object?>>>{};
  int _questions = 0;

  /// Asks the computer to share something.
  Future<Map<String, Object?>> askToShare(Map<String, Object?> question) {
    final n = _questions++, answer = _asked[n] = Completer();
    _say('share', {'n': n, 'ask': question});
    return answer.future
        .timeout(const Duration(seconds: 10))
        .whenComplete(() => _asked.remove(n));
  }

  final _outgoing = <String>{};
  final _wanted = <String>{};
  final _waiting = <String>{};
  final _due = <String>{};
  bool _sending = false;
  bool _closed = false;

  /// Notes still on their way, in both directions.
  int get left =>
      _outgoing.length + _wanted.length + _picturesOut.length + _picturesIn.length;

  /// True once both have compared everything.
  bool compared = false;

  /// Why some note could not be written here.
  String? problem;

  void _say(String type, Map<String, Object?> values, [Uint8List? bytes]) {
    if (!_closed) send((values: {'t': type, ...values}, bytes: bytes));
  }

  void start() {
    problem = null;
    _wanted.clear();
    _say('digest', {
      'parts': replica.digest(),
      'dates': replica.book.isDated(device.id),
      'pictures': true,
      'stays': true,
      if (onShare != null) 'shares': true,
      // Always, so that it says nothing about this device.
      if (letters != null) 'letters': true,
    });
    _notThere.clear();
    if (_knowsPictures) askForPictures(replica.vault.missingPictures());
  }

  /// Notes that wait for another device to join them.
  bool get isWaiting => _waiting.isNotEmpty;

  /// Nobody else did it, so this device does.
  void stopWaiting() {
    if (_waiting.isEmpty) return;
    _due.addAll(_waiting);
    _wanted.addAll(_waiting);
    _say('want', {'ids': _waiting.toList()});
    _waiting.clear();
  }

  void close() {
    _closed = true;
    for (final answer in _asked.values) {
      if (!answer.isCompleted) answer.completeError(const SocketException.closed());
    }
    _waiting.clear();
    _outgoing.clear();
    _wanted.clear();
    _picturesOut.clear();
    _moved.clear();
    letters?.close();
    _part = null;
    final asked = _picturesIn.isNotEmpty;
    _picturesIn.keys.forEach(replica.fetching.remove);
    _picturesIn.clear();
    if (asked) onUnclaimed?.call();
  }

  /// Sends the newest version of a note, soon.
  void push(NoteVersion version) {
    if (_closed) return;
    // Again at the end, so that the latest of many changes goes only once.
    _outgoing
      ..remove(version.id)
      ..add(version.id);
    _pump();
  }

  Future<void> _pump() async {
    if (_sending) return;
    _sending = true;
    // Whoever changes several notes at once is done before the first is sent.
    await null;
    bool hasLetters() => letters?.hasMore ?? false;
    while ((_outgoing.isNotEmpty || hasLetters() || _picturesOut.isNotEmpty) && !_closed) {
      if (_outgoing.isEmpty) {
        hasLetters() ? letters!.sendNext() : _sendPart();
      } else {
        final id = _outgoing.first;
        _outgoing.remove(id);
        try {
          _sendNote(id);
        } on FileSystemException {
          _say('none', {'id': id});
        }
      }
      onProgress?.call();
      await room?.call();
    }
    _sending = false;
  }

  void _sendNote(String id) {
    var version = replica.book.note(id);
    if (version == null) return;
    if (version.deleted) return _say('note', {'v': version.toJson()});
    var bytes = replica.bytesOf(version);
    if (bytes == null) {
      // Changed just now.
      replica.vault.look(version.path);
      replica.scan();
      version = replica.book.note(id)!;
      if (version.deleted) return _say('note', {'v': version.toJson()});
      bytes = replica.bytesOf(version);
    }
    if (bytes == null || bytes.length > Replica.largest) return _say('none', {'id': id});
    if (joins) replica.sent(version, bytes, device.id);
    _say('note', {'v': version.toJson()}, bytes);
  }

  // ---------------------------------------------------------------- pictures

  static const _partLength = 256 << 10;

  /// Older versions know nothing of pictures and would never answer.
  bool _knowsPictures = false;

  /// What the other device asked for, in that order, and how far the first one is.
  final _picturesOut = <PictureName>{};
  ({PictureName name, Uint8List bytes, int at})? _part;

  /// What this one asked for, with the parts that are here.
  final _picturesIn = <PictureName, BytesBuilder>{};

  /// What the other device does not have.
  final _notThere = <PictureName>{};

  /// Asks for pictures, unless another device is sending them already.
  void askForPictures(Iterable<PictureName> names) {
    if (!_knowsPictures || _closed) return;
    final ask = [
      for (final name in names)
        if (!_notThere.contains(name) && replica.fetching.add(name)) name,
    ];
    if (ask.isEmpty) return;
    for (final name in ask) {
      _picturesIn[name] = BytesBuilder(copy: false);
    }
    _say('picture-want', {'names': [for (final name in ask) name.path]});
    onProgress?.call();
  }

  /// Tells the other device about a picture that is here now.
  void offerPicture(PictureName name) {
    if (_knowsPictures) _say('picture-have', {'name': name.path});
  }

  void _sendPart() {
    final name = _picturesOut.first;
    var part = _part;
    if (part == null || part.name != name) {
      final bytes = replica.vault.pictures.read(name);
      if (bytes == null) {
        _picturesOut.remove(name);
        return _say('picture-none', {'name': name.path});
      }
      part = (name: name, bytes: bytes, at: 0);
    }
    final (:bytes, :at, name: _) = part;
    final end = min(at + _partLength, bytes.length);
    _say('picture', {'name': name.path, 'at': at, 'of': bytes.length},
        Uint8List.sublistView(bytes, at, end));
    if (end < bytes.length) {
      _part = (name: name, bytes: bytes, at: end);
    } else {
      _part = null;
      _picturesOut.remove(name);
    }
  }

  void _gotPart(PictureName name, int at, int of, Uint8List bytes) {
    final here = _picturesIn[name];
    if (here == null) return;
    if (at != here.length || of > Pictures.largest || at + bytes.length > of || bytes.isEmpty) {
      return _give(name);
    }
    here.add(bytes);
    if (here.length < of) return;
    try {
      if (!replica.vault.pictures.put(name, here.takeBytes())) return _give(name);
    } on FileSystemException catch (e) {
      problem = 'A picture could not be written: ${e.osError?.message ?? e.message}';
      return _give(name);
    }
    _picturesIn.remove(name);
    replica.fetching.remove(name);
    onPicture?.call(name);
  }

  /// Gives up on getting [name] from this device.
  void _give(PictureName name) {
    _notThere.add(name);
    if (_picturesIn.remove(name) == null) return;
    replica.fetching.remove(name);
    onUnclaimed?.call();
  }

  void receive(Message message) {
    final (:values, :bytes) = message;
    // The screen is not told.
    if ('${values['t']}'.startsWith('letter')) return letters?.receive(values, bytes);
    switch (values['t']) {
      case 'digest':
        // Versions before 0.6.0 do not mention dates and could not use them.
        if (values['dates'] case final bool done when !done || !replica.book.isDated(device.id)) {
          _say('dates', {'notes': replica.dates()});
        }
        _knowsPictures = values['pictures'] == true;
        _compare((values['parts']! as List).cast<String>());
        _notThere.clear();
        askForPictures(replica.vault.missingPictures());
        letters?.met(knows: values['letters'] == true);
        canShare = values['shares'] == true;
        onMet?.call(values['stays'] == true);
      case 'share' when onShare != null:
        onShare!((values['ask']! as Map).cast())
            .then((answer) => _say('share-answer', {'n': values['n'], 'answer': answer}));
      case 'share-answer':
        final answer = _asked[values['n']];
        if (answer != null && !answer.isCompleted) {
          answer.complete((values['answer']! as Map).cast());
        }
      case 'shared':
        shared = {...(values['notes']! as List).cast<String>()};
        onShared?.call();
      case 'dates':
        final changed = replica
            .takeDates([for (final v in values['notes']! as List) (v as List).cast<Object?>()]);
        replica.book.setDated(device.id);
        if (changed) onNotes?.call();
      case 'index':
        _index([
          for (final v in values['notes']! as List)
            NoteVersion.fromJson((v as List).cast<Object?>()),
        ]);
      case 'want':
        _outgoing.addAll((values['ids']! as List).cast<String>());
        _pump();
      case 'note':
        final version = NoteVersion.fromJson((values['v']! as List).cast<Object?>());
        _take(version, bytes ?? (version.deleted ? null : Uint8List(0)));
      case 'none':
        _wanted.remove(values['id']);
      case 'pong':
        // The other one had nothing to compare: an answer comes after all it said.
        compared = true;
      case 'picture-want':
        _picturesOut.addAll(
            [for (final name in values['names']! as List) ?PictureName.parse(name as String)]);
        _pump();
      case 'picture':
        if (PictureName.parse(values['name']! as String) case final name?) {
          _gotPart(name, values['at']! as int, values['of']! as int, bytes ?? Uint8List(0));
        }
      case 'picture-none':
        if (PictureName.parse(values['name']! as String) case final name?) _give(name);
      case 'picture-have':
        if (PictureName.parse(values['name']! as String) case final name?) {
          _notThere.remove(name);
          if (replica.vault.missingPictures().contains(name)) askForPictures([name]);
        }
      case 'have':
        if (joins) {
          replica.confirmed(
              values['id']! as String, Clock.parse(values['clock']! as String), device.id);
        }
    }
    onProgress?.call();
  }

  void _compare(List<String> theirs) {
    final mine = replica.digest();
    final different = {
      for (var i = 0; i < Replica.parts; i++)
        if (mine[i] != theirs[i]) i,
    };
    if (joins) {
      for (final id in replica.book.unsure(device.id)) {
        if (!different.contains(Replica.partOf(id))) replica.book.confirmBase(id, device.id);
      }
    }
    if (different.isEmpty) {
      compared = true;
      return;
    }
    _say('index', {
      'notes': [
        for (final v in replica.book.all())
          if (different.contains(Replica.partOf(v.id))) v.toJson(),
      ],
    });
  }

  void _index(List<NoteVersion> theirs) {
    // The newest first, because those are looked at first.
    // Deleted ones last: one may only be the double of a note that comes with them.
    theirs.sort((a, b) => a.deleted == b.deleted
        ? b.modified.compareTo(a.modified)
        : a.deleted ? 1 : -1);
    final ask = <String>[];
    for (final remote in theirs) {
      final local = replica.book.note(remote.id);
      if (joins) replica.confirmed(remote.id, remote.clock, device.id);
      if (!replica.wants(remote, joins: joins)) {
        if (joins && local != null && local.clock == remote.clock) {
          replica.agreed(local, device.id);
        }
        continue;
      }
      final here = remote.deleted ? null : replica.bytesHere(remote);
      if (remote.deleted || here != null) {
        _take(remote, here);
      } else {
        ask.add(remote.id);
      }
    }
    _wanted.addAll(ask);
    if (ask.isNotEmpty) _say('want', {'ids': ask});
    compared = true;
  }

  void _take(NoteVersion version, Uint8List? bytes) {
    _wanted.remove(version.id);
    if (version.letter case final letter?) {
      final local = replica.book.note(version.id);
      if (local != null && !local.deleted && !(letters?.store.hasMoved(letter) ?? false)) {
        _moved[version.id] = version;
        return;
      }
    }
    if (!_due.remove(version.id) && joins && (waits?.call() ?? false)) {
      final local = replica.book.note(version.id);
      if (local != null &&
          !local.clock.covers(version.clock) &&
          !version.clock.covers(local.clock) &&
          !local.sameAs(version)) {
        _waiting.add(version.id);
        return;
      }
    }
    _waiting.remove(version.id);
    try {
      replica.receive(version, bytes, device, joins: joins);
    } on FileSystemException catch (e) {
      problem = '"${version.path}" could not be written: ${e.osError?.message ?? e.message}';
      return;
    } on VaultException catch (e) {
      problem = e.message;
      return;
    }
    final now = replica.book.note(version.id);
    if (now != null) _say('have', {'id': now.id, 'clock': now.clock.toString()});
    if (now != null && !now.deleted) askForPictures(replica.vault.missingPictures(now.path));
    onNotes?.call();
  }
}
