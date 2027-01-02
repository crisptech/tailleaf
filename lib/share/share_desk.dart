import 'dart:math';

import '../sync/pairing_code.dart';
import '../sync/sync_book.dart';
import '../vault/vault.dart';
import 'share_server.dart';
import 'sharing.dart';

/// Who may read which notes on this computer, and the page for them.
class ShareDesk {
  ShareDesk(this.vault, this.book, {List<int>? ports, required this.onChange})
      : server = ShareServer(vault, book,
            ports: ports ?? ShareServer.usualPorts, onUsed: onChange) {
    _count();
  }

  final Vault vault;
  final SyncBook book;
  final ShareServer server;
  final void Function() onChange;

  static const _codeTime = Duration(days: 7);
  static const longestName = 40;

  /// The ids of all notes that someone may read. Without any, nothing listens.
  Set<String> shared = const {};

  void _count() => shared = book.sharedNotes();

  /// The note is gone, so nobody may find it again if another one takes its place.
  void ended(String note) {
    if (!shared.contains(note)) return;
    book.endShares(note);
    _count();
    onChange();
  }

  /// Does [step] and says how things are then. [note] is the id of one.
  Sharing take(ShareStep step, {String? person, String? name, String? note}) {
    final before = shared;
    final isHere = note != null && !(book.note(note)?.deleted ?? true);
    if (note != null && !isHere && (step == ShareStep.add || step == ShareStep.allow)) {
      throw const VaultException(
          'This note is not on the computer yet. Wait until it is in sync and try again.');
    }
    String who() => person != null && book.people().any((p) => p.id == person)
        ? person
        : throw const VaultException('This person was removed already.');
    switch (step) {
      case ShareStep.look:
        break;
      case ShareStep.add:
        final clean = (name ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
        if (clean.isEmpty) throw const VaultException('Type a name first.');
        if (clean.length > longestName) throw const VaultException('This name is too long.');
        if (book.people().any((p) => p.name.toLowerCase() == clean.toLowerCase())) {
          throw VaultException('There is already someone called $clean.');
        }
        final id = randomId();
        book.transaction(() {
          book.putPerson(id, clean);
          if (note != null) book.share(id, note);
          _newCode(id);
        });
      case ShareStep.allow:
        book.share(who(), note!);
      case ShareStep.deny:
        book.unshare(who(), note!);
      case ShareStep.remove:
        book.removePerson(who());
      case ShareStep.code:
        _newCode(who());
    }
    _count();
    if (step != ShareStep.look && (before.length != shared.length || !before.containsAll(shared))) {
      onChange();
    }
    return _view(isHere ? note : null);
  }

  static final _random = Random.secure();
  static const _letters = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

  void _newCode(String person) => book.putCode(
      person,
      [for (var i = 0; i < 8; i++) _letters[_random.nextInt(32)]].join(),
      DateTime.now().add(_codeTime));

  Sharing _view(String? note) {
    final now = DateTime.now(), people = <Person>[];
    for (final (:id, :name) in book.people()) {
      final code = book.codeOf(id, now), browsers = book.browsersOf(id);
      people.add(Person(
        id: id,
        name: name,
        notes: [
          for (final share in book.sharesWith(id))
            if (book.note(share.note) case final version? when !version.deleted)
              (id: share.note, title: vault.summary(version.path)?.title ?? version.path),
        ],
        code: code == null ? null : PairingCode.group(code.code),
        codeEnds: code?.ends,
        browsers: browsers.length,
        seen: browsers.fold(
            null, (last, seen) => last == null || seen.isAfter(last) ? seen : last),
      ));
    }
    return Sharing(people: people, note: note, problem: server.problem);
  }
}
