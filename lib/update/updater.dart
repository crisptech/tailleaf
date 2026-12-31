import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../sync/peer_session.dart' show Message;
import '../vault/vault.dart' show VaultException;
import 'key.dart';
import 'update_offer.dart';
import 'update_state.dart';

/// What the updater has to know. Can be sent to another isolate.
class UpdateSetup {
  const UpdateSetup({
    required this.home,
    required this.platform,
    required this.build,
    this.folder,
    this.web,
    this.clear = true,
    this.key = updateKey,
  });

  /// Fetched files are kept here. Nothing else may be in it.
  final String home;
  final String platform;
  final int build;

  /// Where new versions appear on this computer, if anywhere.
  final String? folder;

  /// Where releases are published: [releases], or null to ask no server.
  final String? web;

  /// Removes what is left of the last update. Not if one may wait to be installed.
  final bool clear;
  final String key;

  static const releases = 'https://github.com/crisptech/tailleaf/releases/';
}

/// Finds new versions where they are published, in a folder of this computer or on a
/// paired device, fetches them, and passes on those from the folder.
///
/// Everything is checked against the signature here, so neither the server, nor the
/// folder, nor the other device has to be trusted.
class Updater {
  Updater(this.setup, {required this.onChange}) : _folder = setup.folder, _web = setup.web {
    if (setup.clear) _clear();
  }

  static const partLength = 256 << 10;
  static const _patience = Duration(seconds: 20);
  static const _tries = 10;
  static const _pause = Duration(milliseconds: 500);
  static const _askEvery = Duration(hours: 1);
  static const _askAgain = Duration(minutes: 10);

  final UpdateSetup setup;
  final void Function() onChange;

  String? _folder;

  /// What the folder has, and when its file was written.
  UpdateOffer? _own;
  DateTime? _read;

  String? _web;

  /// What the server has, and which one it was: a check by hand works without [_web].
  UpdateOffer? _published;
  String? _publishedAt;

  /// Not at once: the notes come first at the start.
  DateTime _nextAsk = DateTime.now().add(const Duration(seconds: 3));

  /// What paired devices have. The key sends to them.
  final _others = <void Function(Message), UpdateOffer>{};
  final _peers = <void Function(Message)>{};

  double? _done;
  String? _problem;
  Future<String>? _fetching;
  Completer<Uint8List>? _part;
  ({void Function(Message) from, String hash, int at})? _asked;

  bool _fits(UpdateOffer? offer) =>
      offer != null && offer.build > setup.build && offer.files.containsKey(setup.platform);

  /// The newest, and where it is. The folder first, because that is quicker.
  ({UpdateOffer offer, String? web, void Function(Message)? from})? get _best {
    ({UpdateOffer offer, String? web, void Function(Message)? from})? best;
    if (_fits(_own)) best = (offer: _own!, web: null, from: null);
    if (_fits(_published) && _published!.build > (best?.offer.build ?? 0)) {
      best = (offer: _published!, web: _publishedAt, from: null);
    }
    for (final MapEntry(key: from, value: offer) in _others.entries) {
      if (_fits(offer) && offer.build > (best?.offer.build ?? 0)) {
        best = (offer: offer, web: null, from: from);
      }
    }
    return best;
  }

  UpdateState? get state {
    final best = _best;
    return best == null
        ? null
        : UpdateState(version: best.offer.version, done: _done, problem: _problem);
  }

  // ------------------------------------------------------------------ folder

  set folder(String? value) {
    if (value == _folder) return;
    _folder = value;
    _read = null;
    unawaited(look());
  }

  /// Reads the folder again if something changed there.
  Future<void> look() async {
    final folder = _folder;
    final file = folder == null ? null : File(p.join(folder, UpdateOffer.fileName));
    UpdateOffer? found;
    DateTime? written;
    try {
      if (file != null) {
        final stat = await file.stat();
        if (stat.type == FileSystemEntityType.file && stat.size < 1 << 16) {
          written = stat.modified;
          if (written == _read) return;
          found = UpdateOffer.read(await file.readAsString(), key: setup.key);
        }
      }
    } on FileSystemException {
      // For example a drive that is away. The next look may find it.
    }
    if (folder != _folder) return;
    _read = written;
    if (found?.text == _own?.text) return;
    _own = found;
    _problem = null;
    _peers.forEach(_offer);
    onChange();
  }

  // ------------------------------------------------------------------ server

  set web(String? value) {
    if (value == _web) return;
    _web = value;
    _nextAsk = DateTime.now();
    if (_published != null) {
      _published = null;
      onChange();
    }
  }

  /// Asks whether there is a new release, if it is time to. Call it often.
  Future<void> ask() async {
    final web = _web;
    if (web == null || DateTime.now().isBefore(_nextAsk)) return;
    _nextAsk = DateTime.now().add(_askEvery);
    try {
      final found = await _latest(web);
      if (web == _web) _publish(found, web);
    } on Exception {
      // No connection, for example. What was found before still holds.
      if (web == _web) _nextAsk = DateTime.now().add(_askAgain);
    }
  }

  /// Asks [web] at once, because the owner wants to know, also if nothing is asked
  /// by itself. Throws a [VaultException] if there was no proper answer.
  Future<void> check(String web) async {
    final UpdateOffer? found;
    try {
      found = await _latest(web);
    } on Exception {
      throw const VaultException('GitHub did not answer. Is there an internet connection?');
    }
    if (found == null) {
      throw const VaultException('GitHub gave no proper answer. Try again later.');
    }
    if (_web != null) _nextAsk = DateTime.now().add(_askEvery);
    _publish(found, web);
  }

  void _publish(UpdateOffer? found, String web) {
    if (found?.text == _published?.text) return;
    _published = found;
    _publishedAt = web;
    _problem = null;
    onChange();
  }

  /// Null if it is not signed by the maker of the app.
  Future<UpdateOffer?> _latest(String web) async => UpdateOffer.read(
        await _online((client) async {
          final bytes = <int>[];
          final answer = await _get(client, '${web}latest/download/${UpdateOffer.fileName}');
          await for (final part in answer.timeout(_patience)) {
            bytes.addAll(part);
            if (bytes.length > 1 << 16) throw const HttpException('Too long');
          }
          return utf8.decode(bytes);
        }),
        key: setup.key,
      );

  static Future<T> _online<T>(Future<T> Function(HttpClient client) run) async {
    final client = HttpClient()
      ..connectionTimeout = _patience
      ..userAgent = 'Tailleaf';
    try {
      return await run(client);
    } finally {
      client.close(force: true);
    }
  }

  static Future<HttpClientResponse> _get(HttpClient client, String address, {int at = 0}) async {
    final request = await client.getUrl(Uri.parse(address)).timeout(_patience);
    if (at > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$at-');
    final answer = await request.close().timeout(_patience);
    if (answer.statusCode != HttpStatus.ok && answer.statusCode != HttpStatus.partialContent) {
      throw HttpException('Answer ${answer.statusCode}');
    }
    return answer;
  }

  /// Appends to [part], which has [at] bytes already.
  Future<void> _download(String address, UpdateFile file, RandomAccessFile part, int at) =>
      _online((client) async {
        final answer = await _get(client, address, at: at);
        var done = at;
        if (answer.statusCode != HttpStatus.partialContent && at > 0) {
          await part.truncate(0);
          await part.setPosition(done = 0);
        }
        await for (final bytes in answer.timeout(_patience)) {
          done += bytes.length;
          if (done > file.size) {
            throw const VaultException('The file of the new version is damaged.');
          }
          await part.writeFrom(bytes);
          _show(done / file.size);
        }
        if (done < file.size) throw const HttpException('Too short');
      });

  // ------------------------------------------------------------ other devices

  void _offer(void Function(Message) send) =>
      send((values: {'t': 'update', 'offer': _own?.text ?? ''}, bytes: null));

  void connected(void Function(Message) send) {
    _peers.add(send);
    if (_own != null) _offer(send);
  }

  void lost(void Function(Message) send) {
    _peers.remove(send);
    if (_asked?.from == send) _failPart('The connection to the other device broke.');
    if (_others.remove(send) != null) onChange();
  }

  void receive(void Function(Message) from, Message message) {
    final (:values, :bytes) = message;
    switch (values['t']) {
      case 'update':
        final offer = UpdateOffer.read(values['offer']! as String, key: setup.key);
        if (offer == null) {
          if (_others.remove(from) == null) return;
        } else {
          _others[from] = offer;
        }
        onChange();
      case 'update-part':
        unawaited(_give(from, values['hash']! as String, values['at']! as int));
      case 'update-bytes':
        final asked = _asked;
        if (asked == null || asked.from != from) return;
        if (asked.hash != values['hash'] || asked.at != values['at']) return;
        if (bytes == null) {
          _failPart('The other device no longer has this version.');
        } else {
          _asked = null;
          _part!.complete(bytes);
        }
    }
  }

  /// Only ever sends what the signed offer in the folder names.
  Future<void> _give(void Function(Message) to, String hash, int at) async {
    final file = _own?.files.values.where((f) => f.hash == hash).firstOrNull;
    final folder = _folder;
    Uint8List? part;
    if (file != null && folder != null && at >= 0 && at < file.size) {
      try {
        final open = await File(p.join(folder, file.name)).open();
        try {
          await open.setPosition(at);
          part = await open.read(min(partLength, file.size - at));
        } finally {
          await open.close();
        }
      } on FileSystemException {
        // Said below.
      }
    }
    if (!_peers.contains(to)) return;
    to((
      values: {'t': 'update-bytes', 'hash': hash, 'at': at},
      bytes: part == null || part.isEmpty ? null : part,
    ));
  }

  void _failPart(String why) {
    _asked = null;
    final part = _part;
    if (part != null && !part.isCompleted) part.completeError(VaultException(why));
  }

  Future<Uint8List> _askPart(void Function(Message) from, String hash, int at) {
    final part = _part = Completer<Uint8List>();
    _asked = (from: from, hash: hash, at: at);
    from((values: {'t': 'update-part', 'hash': hash, 'at': at}, bytes: null));
    return part.future.timeout(_patience, onTimeout: () {
      _asked = null;
      throw const VaultException('The other device does not answer.');
    });
  }

  // ------------------------------------------------------------------- fetch

  /// Brings the new version to this device. Returns the checked file.
  Future<String> fetch() => _fetching ??= _fetch().whenComplete(() {
        _fetching = null;
        _done = null;
        onChange();
      });

  Future<String> _fetch() async {
    final best = _best;
    if (best == null) throw const VaultException('There is no new version.');
    final file = best.offer.files[setup.platform]!;
    final ready = File(p.join(setup.home, file.name));
    // Named after what it must become, so that a broken one can go on later.
    final part = File(p.join(setup.home, '${file.hash.substring(0, 16)}.part'));
    _problem = null;
    _show(0);
    try {
      await Directory(setup.home).create(recursive: true);
      if (await _isRight(ready, file)) return ready.path;
      var at = await part.exists() ? await part.length() : 0;
      if (at > file.size) {
        await part.delete();
        at = 0;
      }
      final goesOn = at > 0;
      final from = best.from;
      final folder = _folder;
      final web = best.web;
      if (from == null && web == null && folder == null) throw const VaultException('There is no new version.');
      final source = from == null && web == null
          ? await File(p.join(folder!, file.name)).open()
          : null;
      final out = await part.open(mode: FileMode.append);
      try {
        if (web != null && at < file.size) {
          // Not from the latest release: that may be another one by now.
          final address = '${web}download/v${best.offer.version}/${file.name}';
          for (var tries = 1;; tries++) {
            try {
              await _download(address, file, out, at);
              break;
            } on VaultException {
              rethrow;
            } on Exception {
              // On the way a phone changes networks. It goes on while more arrives.
              final now = await out.length();
              if (tries == _tries || now <= at) rethrow;
              at = now;
              await Future<void>.delayed(_pause);
            }
          }
          at = file.size;
        }
        await source?.setPosition(at);
        while (at < file.size) {
          final wanted = min(partLength, file.size - at);
          final bytes =
              source == null ? await _askPart(from!, file.hash, at) : await source.read(wanted);
          if (bytes.isEmpty || bytes.length > wanted) {
            throw const VaultException('The file of the new version is damaged.');
          }
          await out.writeFrom(bytes);
          at += bytes.length;
          _show(at / file.size);
        }
        await out.flush();
      } finally {
        await out.close();
        await source?.close();
      }
      if (!await _isRight(part, file)) {
        await part.delete();
        // What was here from before may be the reason.
        if (goesOn) return await _fetch();
        throw const VaultException('The file of the new version is damaged.');
      }
      if (await ready.exists()) await ready.delete();
      return (await part.rename(ready.path)).path;
    } on VaultException catch (e) {
      _problem = e.message;
      rethrow;
    } on FileSystemException catch (e) {
      _problem = 'The new version could not be fetched: ${e.osError?.message ?? e.message}';
      throw VaultException(_problem!);
    } on Exception {
      // The parts that came are kept.
      _problem = 'The new version could not be fetched. Is there an internet connection?';
      throw VaultException(_problem!);
    }
  }

  void _show(double done) {
    // A hundred steps are enough for the screen.
    if (_done != null && done < 1 && done - _done! < 0.01) return;
    _done = done;
    onChange();
  }

  static Future<bool> _isRight(File file, UpdateFile wanted) async =>
      await file.exists() &&
      await file.length() == wanted.size &&
      '${await sha256.bind(file.openRead()).first}' == wanted.hash;

  /// What is left of the last update. The installer may still hold its file; then
  /// the next start removes it.
  void _clear() {
    try {
      for (final file in Directory(setup.home).listSync().whereType<File>()) {
        file.deleteSync();
      }
    } on FileSystemException {
      // Nothing there, or still in use.
    }
  }
}
