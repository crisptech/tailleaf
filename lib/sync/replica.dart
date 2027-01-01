import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../vault/note_file.dart';
import '../vault/picture_name.dart';
import '../vault/vault.dart';
import 'merge.dart';
import 'sync_book.dart';
import 'version.dart';

/// Called with each version that other devices should get. [from] is the device
/// that has it already.
typedef Announce = void Function(NoteVersion version, String? from);

/// One device's copy of the notes, and the rules for versions from others.
///
/// It knows nothing of networks. Whatever order versions arrive in, and however
/// often, all copies end up the same once each has seen what the others have.
class Replica {
  /// Pictures that some device is sending, so that no other is asked as well.
  final fetching = <PictureName>{};

  Replica(this.vault, this.book, {required this.announce}) {
    final known = book.all().where((v) => !v.deleted).length;
    // The folder was emptied or swapped while the app was closed. That must not
    // count as deleting every note on the other devices as well.
    if (known > 5 && vault.hashes().isEmpty) book.forgetNotes();
    scan(everything: true);
    _mendDates();
  }

  /// Larger files are left out.
  static const largest = 16 << 20;

  final Vault vault;
  final SyncBook book;
  final Announce announce;

  int _now() => DateTime.now().millisecondsSinceEpoch;

  /// Versions before 0.6.0 took the moment sync first saw a note for its date. The
  /// file knows better: it cannot have been changed later than its own date says.
  void _mendDates() {
    final times = vault.modifiedTimes();
    final wrong = [
      for (final v in book.all())
        if (times[v.path] case final time?
            when !v.deleted && v.modified - time >= Vault.sameTime)
          v.change(modified: time),
    ];
    if (wrong.isNotEmpty) book.transaction(() => wrong.forEach(book.put));
  }

  /// The date of every note, for a device that may have wrong ones.
  List<List<Object>> dates() => [
        for (final v in book.all())
          if (!v.deleted) [v.id, v.hash.substring(0, 8), v.modified],
      ];

  /// Takes over [theirs] where they are older for the same text. Wrong dates are always
  /// too late, never too early. Returns whether any was.
  bool takeDates(List<List<Object?>> theirs) {
    final older = <NoteVersion>[];
    for (final [id, hash, modified] in theirs) {
      final v = book.note(id! as String);
      if (v == null || v.deleted || !v.hash.startsWith(hash! as String)) continue;
      if (v.modified - (modified! as int) >= Vault.sameTime) {
        older.add(v.change(modified: modified as int));
      }
    }
    if (older.isEmpty) return false;
    book.transaction(() => older.forEach(book.put));
    for (final v in older) {
      if (vault.hashOf(v.path) == v.hash) vault.setModified(v.path, v.modified);
    }
    return true;
  }

  void _store(NoteVersion version, {String? from}) {
    book.put(version);
    if (version.deleted) book.removeBases(version.id);
    announce(version, from);
  }

  // ------------------------------------------------------------ this device

  /// Gives everything that was changed on this device a new version.
  void scan({bool everything = false}) {
    final Iterable<String> paths;
    Map<String, String>? hashes;
    if (everything) {
      hashes = vault.hashes();
      paths = {
        ...hashes.keys,
        for (final v in book.all())
          if (!v.deleted) v.path,
      };
    } else {
      if (vault.touched.isEmpty) return;
      paths = vault.touched.toList();
    }
    vault.touched.clear();
    String? hashOf(String path) => hashes == null ? vault.hashOf(path) : hashes[path];

    final gone = <NoteVersion>[], fresh = <(String, String)>[], changed = <NoteVersion>[];
    for (final path in paths) {
      final hash = hashOf(path);
      final known = book.at(path);
      if (hash == null) {
        if (known != null && known.path == path && !vault.exists(path)) gone.add(known);
      } else if (known == null) {
        fresh.add((path, hash));
      } else if (known.hash != hash || known.path != path) {
        changed.add(known.change(path: path, hash: hash));
      }
    }
    // A name that only changed its capitals.
    gone.removeWhere((v) => changed.any((other) => other.id == v.id));
    if (gone.isEmpty && fresh.isEmpty && changed.isEmpty) return;
    final done = <NoteVersion>[];
    book.transaction(() {
      void store(NoteVersion v) {
        // The date of the file, which may be much older than this moment.
        final now = _now(), file = v.deleted ? null : vault.modifiedOf(v.path);
        final next = v.change(
            clock: v.clock.next(book.me), modified: file == null || file > now ? now : file);
        book.put(next);
        if (next.deleted) book.removeBases(next.id);
        done.add(next);
      }

      changed.forEach(store);
      for (final (path, hash) in fresh) {
        // The same text under another name is a renamed note.
        final before = gone.where((v) => v.hash == hash).firstOrNull;
        if (before != null) {
          gone.remove(before);
          store(before.change(path: path));
        } else {
          store(NoteVersion(
              id: randomId(), path: path, hash: hash, clock: const Clock({}), modified: 0));
        }
      }
      for (final v in gone) {
        store(v.change(hash: ''));
      }
    });
    for (final v in done) {
      announce(v, null);
    }
  }

  /// The file of [version], or null if it was changed since.
  Uint8List? bytesOf(NoteVersion version) {
    if (version.deleted || !vault.exists(version.path)) return null;
    final bytes = vault.read(version.path);
    return hashBytes(bytes) == version.hash ? bytes : null;
  }

  /// The note at [path] is in a private folder now: [letter] says where. It goes away
  /// here without a trace, and on the other devices once they have the letter. False if
  /// it was changed since [hash], and then it stays.
  bool moveAway(String path, String hash, String letter) {
    vault.look(path);
    scan();
    final v = book.at(path);
    if (v == null || v.hash != hash) return false;
    // Everybody knows first. If the app is stopped now, the file counts as a new note:
    // there are two of it, and none is lost.
    _store(v.change(path: '>$letter', hash: '', clock: v.clock.next(book.me)));
    diskStep();
    vault.purge(path);
    vault.touched.clear();
    _dirty = true;
    return true;
  }

  /// Something was removed that must not be found any more.
  late bool _dirty = vault.needsScrub;

  /// Takes what was moved away out of the databases for good, if there is anything.
  void scrub() {
    if (!_dirty) return;
    vault.scrub();
    book.scrub();
    _dirty = false;
  }

  // ------------------------------------------------------------ comparing

  static const parts = 256;

  static int partOf(String id) => int.tryParse(id.substring(0, 2), radix: 16) ?? 0;

  /// One short code for each [parts]th of the notes. The same on two devices
  /// exactly if they have the same versions.
  List<String> digest() {
    final all = List.generate(parts, (_) => StringBuffer());
    for (final v in book.all()) {
      all[partOf(v.id)].write('${v.id} ${v.clock} ${v.hash} ${v.deleted ? '' : v.path}\n');
    }
    return [
      for (final part in all)
        part.isEmpty ? '' : sha256.convert(utf8.encode(part.toString())).toString().substring(0, 16),
    ];
  }

  /// Whether [remote] has something this device lacks. If both have, only the
  /// device that joins needs it: the other one gets the result.
  bool wants(NoteVersion remote, {required bool joins}) {
    final local = book.note(remote.id);
    if (local == null) return true;
    if (local.clock.covers(remote.clock)) {
      return local.clock == remote.clock && !local.sameAs(remote) && joins;
    }
    return joins || remote.clock.covers(local.clock) || local.sameAs(remote);
  }

  /// The bytes of [remote] if this device happens to have them.
  Uint8List? bytesHere(NoteVersion remote) {
    final here = book.at(remote.path);
    return here == null || here.hash != remote.hash ? null : bytesOf(here);
  }

  // ------------------------------------------------------------ common text

  /// [bytes] go to [device]. They become the common text once it has them.
  void sent(NoteVersion version, Uint8List bytes, String device) =>
      book.putBase(version, device, bytes, sure: false);

  /// [device] says that it has everything up to [clock].
  void confirmed(String id, Clock clock, String device) {
    final waiting = book.base(id, device, sure: false);
    if (waiting != null && clock.covers(waiting.version.clock)) book.confirmBase(id, device);
  }

  /// Both have the same version already.
  void agreed(NoteVersion version, String device) {
    if (version.deleted) return;
    if (book.baseHash(version.id, device) == version.hash) return;
    final bytes = bytesOf(version);
    if (bytes != null) book.putBase(version, device, bytes, sure: true);
  }

  // ------------------------------------------------------------ other devices

  /// Takes in a version from [device]. [joins] is true on the one device of the
  /// two that joins changes made on both, so that they never do it twice.
  /// [bytes] is null if the note was deleted.
  void receive(NoteVersion remote, Uint8List? bytes, Device device, {required bool joins}) {
    if (!remote.deleted && (bytes == null || hashBytes(bytes) != remote.hash)) return;
    // What is on the disk right now counts, not what was there a moment ago.
    final before = book.note(remote.id);
    if (before != null && !before.deleted) vault.look(before.path);
    scan();
    final local = book.note(remote.id);
    if (joins) confirmed(remote.id, remote.clock, device.id);
    _take(local, remote, bytes, device, joins);
    if (joins && bytes != null) {
      final now = book.note(remote.id);
      final base = book.base(remote.id, device.id, sure: true);
      if (now != null &&
          !now.deleted &&
          now.clock.covers(remote.clock) &&
          (base == null || remote.clock.covers(base.version.clock))) {
        book.putBase(remote, device.id, bytes, sure: true);
      }
    }
    vault.touched.clear();
  }

  void _take(
      NoteVersion? local, NoteVersion remote, Uint8List? bytes, Device device, bool joins) {
    if (local == null) {
      if (remote.deleted) return _store(remote, from: device.id);
      return _place(null, remote, bytes!, device, from: device.id);
    }
    final same = local.sameAs(remote);
    if (local.clock.covers(remote.clock) && (same || local.clock != remote.clock)) return;
    if (same) {
      final modified = remote.modified < local.modified ? remote.modified : local.modified;
      if (!local.deleted) vault.setModified(local.path, modified);
      return _store(local.change(clock: local.clock.join(remote.clock), modified: modified),
          from: device.id);
    }
    if (remote.clock.covers(local.clock) && local.clock != remote.clock) {
      if (!remote.deleted) return _place(local, remote, bytes!, device, from: device.id);
      if (remote.letter == null) {
        vault.delete(local.path);
      } else {
        vault.purge(local.path);
        _dirty = true;
      }
      return _store(remote, from: device.id);
    }
    if (!joins) return;

    final clock = local.clock.join(remote.clock).next(book.me);
    // A note that someone went on writing in is not deleted.
    if (local.deleted) return _place(local, remote.change(clock: clock), bytes!, device);
    if (remote.deleted) return _store(local.change(clock: clock));

    final common = book.base(remote.id, device.id, sure: true);
    final path = common != null && common.version.path == local.path ? remote.path : local.path;
    final mine = vault.read(local.path);
    try {
      final old = common == null ? null : NoteText.decode(common.bytes).text;
      final ours = NoteText.decode(mine);
      final joined = ours.withText(mergeTexts(
        old,
        ours.text,
        NoteText.decode(bytes!).text,
        source: 'on ${device.name}',
      ));
      final result = joined.encode();
      _place(
        local,
        remote.change(
          path: path,
          hash: hashBytes(result),
          clock: clock,
          modified: remote.modified > local.modified ? remote.modified : local.modified,
        ),
        result,
        device,
      );
    } on FormatException {
      // Not text. Both files stay, the other one under a new name.
      final copy = vault.freePath(local.path);
      vault.put(copy, bytes!, DateTime.fromMillisecondsSinceEpoch(remote.modified));
      _store(NoteVersion(
        id: randomId(),
        path: copy,
        hash: remote.hash,
        clock: Clock({book.me: 1}),
        modified: remote.modified,
      ));
      _store(local.change(clock: clock));
    }
  }

  /// Makes [version] the current one of its note, which is [local] so far.
  void _place(NoteVersion? local, NoteVersion version, Uint8List bytes, Device device,
      {String? from}) {
    var next = version;
    final safe = Vault.safePath(version.path);
    if (safe != version.path) next = next.change(path: safe, clock: next.clock.next(book.me));

    if (book.at(next.path) == null && vault.exists(next.path)) {
      // Another program made this file a moment ago.
      vault.look(next.path);
      scan();
    }
    final other = book.at(next.path);
    if (other != null && other.id != next.id) {
      vault.look(other.path);
      scan();
    }
    final there = book.at(next.path);
    if (there != null && there.id != next.id) {
      // Two notes got the same name on two devices. Both devices must decide the
      // same way without asking, so the ids decide.
      final wins = next.id.compareTo(there.id) < 0;
      if (there.hash == next.hash) {
        // They are the same note, for example from a folder copied by hand.
        if (!wins) {
          if (local != null && !local.deleted) {
            vault.delete(local.path);
            vault.moved[local.path] = there.path;
          }
          return _store(next.change(hash: '', clock: next.clock.next(book.me)));
        }
        _store(there.change(hash: '', clock: there.clock.next(book.me)));
      } else if (wins) {
        final free = vault.freePath(there.path);
        vault.rename(there.path, free);
        vault.moved[there.path] = free;
        _store(there.change(path: free, clock: there.clock.next(book.me)));
      } else {
        next = next.change(path: vault.freePath(next.path), clock: next.clock.next(book.me));
      }
    }

    if (local != null && !local.deleted && local.path != next.path) {
      if (vault.exists(next.path) && local.path.toLowerCase() != next.path.toLowerCase()) {
        // The same note is there already, so this file is one too many.
        vault.delete(local.path);
      } else {
        vault.rename(local.path, next.path);
      }
      vault.moved[local.path] = next.path;
    }
    if (vault.hashOf(next.path) != next.hash) {
      vault.put(next.path, bytes, DateTime.fromMillisecondsSinceEpoch(next.modified));
    } else {
      vault.setModified(next.path, next.modified);
    }
    vault.writers[next.path] = 'on ${device.name}';
    _store(next, from: identical(next, version) ? from : null);
  }
}
