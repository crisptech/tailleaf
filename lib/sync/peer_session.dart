import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../vault/vault.dart';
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
class PeerSession {
  PeerSession(
    this.replica,
    this.device, {
    required this.joins,
    required this.send,
    this.room,
    this.waits,
    this.onNotes,
    this.onProgress,
  });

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
  final void Function()? onProgress;

  final _outgoing = <String>{};
  final _wanted = <String>{};
  final _waiting = <String>{};
  final _due = <String>{};
  bool _sending = false;
  bool _closed = false;

  /// Notes still on their way, in both directions.
  int get left => _outgoing.length + _wanted.length;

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
    _say('digest', {'parts': replica.digest(), 'dates': replica.book.isDated(device.id)});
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
    _waiting.clear();
    _outgoing.clear();
    _wanted.clear();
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
    while (_outgoing.isNotEmpty && !_closed) {
      final id = _outgoing.first;
      _outgoing.remove(id);
      try {
        _sendNote(id);
      } on FileSystemException {
        _say('none', {'id': id});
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

  void receive(Message message) {
    final (:values, :bytes) = message;
    switch (values['t']) {
      case 'digest':
        // Versions before 0.6.0 do not mention dates and could not use them.
        if (values['dates'] case final bool done when !done || !replica.book.isDated(device.id)) {
          _say('dates', {'notes': replica.dates()});
        }
        _compare((values['parts']! as List).cast<String>());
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
    onNotes?.call();
  }
}
