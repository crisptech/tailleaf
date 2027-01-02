import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sodium/sodium_sumo.dart' show CryptoPwhashAlgorithm, SodiumSumo;

import '../share/share_desk.dart';
import '../share/share_server.dart' show Door;
import '../share/sharing.dart';
import '../update/updater.dart';
import '../vault/key_file.dart';
import '../vault/picture_name.dart';
import '../vault/vault.dart';
import 'letters.dart';
import 'local_network.dart';
import 'pairing_code.dart';
import 'peer_session.dart';
import 'replica.dart';
import 'sync_book.dart';
import 'sync_state.dart';
import 'version.dart';
import 'wire.dart';

/// What sync has to know about this device. Can be sent to another isolate.
class SyncSetup {
  const SyncSetup({
    required this.bookFile,
    required this.name,
    required this.mobile,
    this.address,
    this.shownAddress,
    this.local,
    this.ports = usualPorts,
    this.pagePorts,
    this.update,
    this.boxes,
    this.asleep = false,
    this.heartbeat = const Duration(minutes: 5),
  });

  final String bookFile;

  /// What other devices call this one.
  final String name;
  final bool mobile;

  /// Only for tests on one computer. Otherwise the Tailscale address is used. Empty if
  /// there is no Tailscale.
  final String? address;

  /// What others have to call to reach this device, if that differs. Only for tests.
  final String? shownAddress;

  /// The network without Tailscale, if it is known from the start. Else the app says it
  /// with [SyncEngine.setNetworks].
  final LocalNetwork? local;

  /// Where this device can be called: the first of these that is free. The others
  /// must know the same ones, in the same order.
  final List<int> ports;

  /// The same for the page with shared notes. Only for tests.
  final List<int>? pagePorts;

  /// Windows sets blocks of ports aside for virtual machines, others each time. So
  /// the later ones are far from each other. Versions before 0.5.1 know the first four.
  static const usualPorts = [47800, 47801, 47802, 47803, 17853, 23687, 31247, 39461];

  /// How to find new versions of the app. Null if it cannot replace itself.
  final UpdateSetup? update;

  /// Where the private folders are, if there are any. Their letters are carried without
  /// being opened.
  final String? boxes;

  /// Nobody looks at the app, so sync begins with [SyncEngine.wake] or
  /// [SyncEngine.syncOnce].
  final bool asleep;

  /// How often a computer asks a phone whose app is closed whether it is still there.
  final Duration heartbeat;
}

/// Finds the paired devices, keeps connections to them and pairs new ones.
///
/// It only ever listens on the Tailscale address, and in networks that the owner allowed,
/// where it encrypts everything itself. It only talks to addresses of the same network.
/// It calls no server; only [updater] may ask one for new versions.
/// As long as no device is paired and nobody is about to pair one, it does not
/// listen at all.
class SyncEngine {
  SyncEngine(this.vault, this.setup,
      {required this.onNotes, required this.onState, this.onLetters}) {
    book = SyncBook.open(
      File(vault.isSealed ? VaultPlace.sealed(setup.bookFile) : setup.bookFile),
      key: vault.keys?.book,
    );
    replica = Replica(vault, book, announce: _announce);
    _devices = book.devices();
    if (!setup.mobile) desk = ShareDesk(vault, book, ports: setup.pagePorts, onChange: _shareChanged);
    if (setup.update case final update?) updater = Updater(update, onChange: _tell);
    if (setup.local case final local?) _networks = [local];
    _tick();
    _beat();
  }

  static const _silence = Duration(seconds: 12);
  static const _dead = Duration(seconds: 30);
  static const _codeTime = Duration(minutes: 10);
  static const _codeTries = 5;

  /// What a phone answers that does not rest any more.
  static const _sleeps = 'This phone is not connected now.';

  final Vault vault;
  final SyncSetup setup;

  /// Sync changed notes on this device.
  final void Function() onNotes;
  final void Function(SyncState state) onState;

  /// Letters came in for this box.
  final void Function(String box)? onLetters;

  late final letters = setup.boxes == null ? null : LetterStore(Directory(setup.boxes!));

  /// Letters of a box were written here, or came from another device than [from].
  void lettersChanged([String? from]) {
    for (final link in _links.values) {
      if (link.device.id != from) link.session.letters?.changed();
    }
  }

  void _gotLetters(String box, String from) {
    _newLetters.add(from);
    onLetters?.call(box);
  }

  /// Devices that sent letters which the others are told about together.
  final _newLetters = <String>{};

  late final SyncBook book;
  late final Replica replica;
  Updater? updater;

  /// Who may read which notes in a browser. Only a computer shows them.
  ShareDesk? desk;
  DateTime _nextVersionLook = DateTime(0);

  /// Null while a phone rests and there is nothing to do.
  Timer? _timer;

  void _beat() {
    if (_stopped || _timer != null) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    // At once, because the phone may fall asleep again any moment.
    if (_resting) onState(state);
  }

  /// Phones that want to stay connected while their app is closed. Only these are called.
  late final Set<String> _restingPhones = book.resting();

  /// Computers whose version does not know phones that rest.
  final _outdated = <String>{};
  late List<Device> _devices;

  final _links = <String, _Link>{};
  final _dialing = <String>{};
  final _nextDial = <String, DateTime>{};
  final _failures = <String, int>{};
  final _problems = <String, String>{};
  int _answering = 0;

  final _tailnet = _Net();

  /// The network that the device is in without Tailscale, if the owner allowed it.
  final _home = _Net();
  LocalNetwork? _local;
  List<LocalNetwork> _networks = const [];
  late final Set<String> _allowed = book.networks();

  bool get _hasNetwork => _tailnet.address != null || _home.address != null;
  bool get _listens => _tailnet.server != null || _home.server != null;
  String? get _bindProblem => _tailnet.problem ?? _home.problem;

  late final SodiumSumo _sodium = vault.keys?.sodium ?? loadSodium();
  DateTime _nextLook = DateTime(0);
  bool _pairing = false;
  late bool _awake = !setup.asleep;
  bool _stopped = false;
  bool _ticking = false;
  DateTime _lastTick = DateTime.now();

  PairingCode? _code;
  DateTime? _codeEnds;

  /// What the code becomes on a network that is not encrypted.
  ({Uint8List salt, List<int> key})? _slowCode;
  int _tries = 0;

  // ------------------------------------------------------------------- state

  Timer? _telling;

  void _tell() => _telling ??= Timer(const Duration(milliseconds: 60), () {
        _telling = null;
        if (!_stopped) onState(state);
      });

  SyncState get state => SyncState(
        network: _hasNetwork,
        local: switch (_candidate) {
          final local? => LocalState(
              name: local.name, isPrivate: local.isPrivate, allowed: _allowed.contains(local.id)),
          null => null,
        },
        usesLocal: _allowed.isNotEmpty,
        problem: _bindProblem,
        code: _code?.toString(),
        codeEnds: _codeEnds,
        update: updater?.state,
        busy: _resting && _timer != null,
        looksAround: _pairing || _allowed.isNotEmpty || _shares,
        shared: _sharedPaths,
        devices: [
          for (final d in _devices)
            DeviceState(
              id: d.id,
              name: d.name,
              mobile: d.mobile,
              connected: _links.containsKey(d.id),
              left: _links[d.id]?.session.left ?? 0,
              comparing: !(_links[d.id]?.session.compared ?? true),
              seen: d.seen,
              problem: _links[d.id]?.session.problem ?? _problems[d.id],
              outdated: _outdated.contains(d.id),
            ),
        ],
      );

  /// Whether many notes are arriving.
  bool get isFilling => _links.values.any((link) => link.session.left > 10);

  void _putDevice(Device device) {
    book.putDevice(device);
    _devices = book.devices();
    _tell();
  }

  void _announce(NoteVersion version, String? from) {
    if (version.deleted) desk?.ended(version.id);
    for (final link in _links.values) {
      if (link.device.id != from) link.session.push(version);
    }
  }

  /// The screen shows it, and devices that asked for it in vain can have it now.
  void _gotPicture(PictureName name, String from) {
    onNotes();
    for (final link in _links.values) {
      if (link.device.id != from) link.session.offerPicture(name);
    }
  }

  /// One device cannot send some pictures after all, so the others are asked.
  void _askForPictures() => scheduleMicrotask(() {
        if (_stopped || _links.isEmpty) return;
        final missing = vault.missingPictures();
        for (final link in _links.values) {
          link.session.askForPictures(missing);
        }
      });

  // ----------------------------------------------------------------- network

  /// The address of this device on the tailnet, if it is connected.
  Future<InternetAddress?> _findAddress() async {
    if (setup.address case final given?) return given.isEmpty ? null : InternetAddress(given);
    final all = await NetworkInterface.list(type: InternetAddressType.IPv4);
    for (final interface in all) {
      // Phone networks use the same range of addresses, so the name counts too.
      if (!RegExp('tailscale|tun', caseSensitive: false).hasMatch(interface.name)) continue;
      for (final address in interface.addresses) {
        if (address.rawAddress[0] == 100 && address.rawAddress[1] & 0xC0 == 64) return address;
      }
    }
    return null;
  }

  /// Addresses of Tailscale.
  bool _isNear(InternetAddress other) {
    final a = _tailnet.address?.rawAddress, b = other.rawAddress;
    return a != null && b.length == 4 && a[0] == b[0] && a[1] & 0xC0 == b[1] & 0xC0;
  }

  /// The network that the screen speaks of.
  LocalNetwork? get _candidate =>
      _networks.where((n) => _allowed.contains(n.id)).firstOrNull ??
      _networks.where((n) => n.isPrivate).firstOrNull ??
      _networks.firstOrNull;

  /// The networks that this device is in now, without Tailscale.
  void setNetworks(List<LocalNetwork> networks) {
    if (networks.length == _networks.length &&
        networks.indexed.every((n) => _networks[n.$1] == n.$2)) {
      return;
    }
    _networks = networks;
    _nextLook = DateTime(0);
    _tell();
    if (_resting) _beat();
    _tick();
  }

  /// Whether the network that this device is in now may be used without Tailscale.
  void useNetwork(bool on) {
    final local = _candidate;
    if (local == null) throw const VaultException('This device is in no network.');
    if (on ? !_allowed.add(local.id) : !_allowed.remove(local.id)) return;
    book.allowNetwork(local.id, on);
    _nextLook = DateTime(0);
    _nextDial.clear();
    _failures.clear();
    _tell();
    if (_resting) _beat();
    _tick();
  }

  // ------------------------------------------------------------------- share

  /// Someone looked at who may read what, so the address of the page is of interest.
  bool _shares = false;

  Set<String> get _sharedPaths {
    final ids = desk?.shared ?? {for (final link in _links.values) ...link.session.shared};
    return {
      for (final id in ids)
        if (book.note(id) case final version? when !version.deleted) version.path,
    };
  }

  void _shareChanged() {
    if (_stopped) return;
    for (final link in _links.values) {
      if (link.device.mobile) link.session.tellShared(desk!.shared);
    }
    _nextLook = DateTime(0);
    _tell();
    _tick();
  }

  /// The places where the page may be reached now.
  List<Door> get _doors => [
        if (desk!.shared.isNotEmpty) ...[
          if (_tailnet.address case final address?) (address: address, lets: _isNear),
          if (_home.address case final address?) (address: address, lets: _local!.contains),
        ],
      ];

  Future<Map<String, Object?>> _answerShare(Map<String, Object?> ask) async {
    try {
      final found = await _shareHere(
        ShareStep.values.byName('${ask['do']}'),
        person: ask['person'] as String?,
        name: ask['name'] as String?,
        note: ask['note'] as String?,
      );
      return found.toJson();
    } on VaultException catch (e) {
      return {'error': e.message};
    } on ArgumentError {
      return {'error': 'The computer needs the newest version of Tailleaf for this.'};
    }
  }

  Future<Sharing> _shareHere(ShareStep step, {String? person, String? name, String? note}) async {
    if (!_shares) {
      _shares = true;
      _nextLook = DateTime(0);
      _tell();
    }
    desk!.take(step, person: person, name: name, note: note);
    // The door may have to open first, and only then the link is certain. One look may be
    // on its way that knew nothing of this.
    await _look();
    await _look();
    if (_stopped) throw const VaultException('The notes were closed.');
    final found = desk!.take(ShareStep.look, note: note);
    final port = desk!.server.places;
    final usual = book.gate ?? desk!.server.ports.first;
    String link(InternetAddress at) => 'http://${at.address}:${port[at] ?? usual}';
    return Sharing(
      people: found.people,
      note: found.note,
      problem: found.problem,
      links: [
        if (_home.address case final address?) (address: link(address), isLocal: true),
        if (_tailnet.address case final address?) (address: link(address), isLocal: false),
      ],
    );
  }

  /// See [SyncControl.share].
  Future<Sharing> share(ShareStep step, {String? person, String? name, String? path}) async {
    replica.scan();
    final note = path == null ? null : book.at(path)?.id;
    if (path != null && note == null && step != ShareStep.look) {
      throw const VaultException('This note was moved or deleted.');
    }
    if (desk != null) return _shareHere(step, person: person, name: name, note: note);
    final computers = [for (final link in _links.values) if (!link.device.mobile) link];
    final link = computers.where((l) => l.session.canShare).firstOrNull;
    if (link == null) {
      throw VaultException(computers.isEmpty
          ? 'Your computer shows the shared notes, and it is not connected now.'
          : 'Your computer needs the newest version of Tailleaf to share notes.');
    }
    final Map<String, Object?> answer;
    try {
      answer = await link.session.askToShare(
          {'do': step.name, 'person': person, 'name': name, 'note': note});
    } on Exception {
      throw const VaultException('The computer did not answer. Try again.');
    }
    if (answer['error'] case final String error) throw VaultException(error);
    return Sharing.fromJson(answer);
  }

  Future<void>? _looking;

  /// Looks at the networks, one look at a time.
  Future<void> _look() => _looking ??= _lookOnce().whenComplete(() => _looking = null);

  Future<void> _lookOnce() async {
    final now = DateTime.now();
    if (now.isBefore(_nextLook)) return;
    // Looking is cheap but not free: seldom while all is well.
    final others = _pairing || _devices.isNotEmpty;
    _nextLook =
        now.add(Duration(seconds: _links.isNotEmpty ? 60 : (!_listens && others ? 2 : 10)));
    final wanted = others || _shares || (desk?.shared.isNotEmpty ?? false);
    InternetAddress? found;
    if (wanted) {
      try {
        found = await _findAddress();
      } on SocketException {
        return;
      }
    }
    if (_stopped) return;
    final moved = await _listen(_tailnet, found, _accept, always: others);
    if (_stopped) return;
    final local = _candidate;
    final use = wanted && local != null && local.isPrivate && _allowed.contains(local.id);
    final before = _home.address;
    if (_local != local) _metHere = false;
    _local = use ? local : null;
    final went = await _listen(_home, use ? local.ip : null, _acceptSealed,
        // A phone is only called where it found its computer.
        always: others && (!setup.mobile || _pairing || _metHere));
    if (_stopped) return;
    if (desk case final desk?) await desk.server.openAt(_doors);
    if (_stopped) return;
    if (before != null && before != _home.address) {
      for (final link in [..._links.values]) {
        if (link.net != _home) continue;
        // The phone has not noticed yet, and where it was it is still.
        if (!setup.mobile) _callBack.add(link.device.id);
        link.close();
      }
    }
    if (!_hasNetwork) _hideCode();
    if (!moved && !went) return;
    _nextDial.clear();
    _failures.clear();
    _tell();
  }

  /// This phone met a computer in the network that it is in now.
  bool _metHere = false;

  /// Phones that are called once although they do not rest: this computer got another
  /// address and they cannot know.
  final _callBack = <String>{};

  /// Makes [net] listen at [address], if it does not. Returns whether anything changed.
  Future<bool> _listen(_Net net, InternetAddress? address, void Function(Socket) accept,
      {required bool always}) async {
    final changed = address != net.address;
    if (!changed && (address == null || always == (net.server != null))) return false;
    await net.close();
    if (_stopped) return true;
    net.address = address;
    if (address == null || !always) return changed;
    for (var place = 0; place < setup.ports.length; place++) {
      try {
        final server = await ServerSocket.bind(address, setup.ports[place]);
        if (_stopped) {
          await server.close();
          return true;
        }
        net
          ..server = server
          ..place = place;
        void forget() {
          if (net.server == server) net.server = null;
          _nextLook = DateTime(0);
        }

        server.listen(accept, onError: (_) => forget(), onDone: forget);
        break;
      } on SocketException {
        // Taken, for example by a second window.
      }
    }
    if (net.server == null) {
      net.problem = 'Other programs use the ports that Tailleaf needs.';
    } else if (net == _home) {
      net.beacon = await Beacon.start(_local!, setup.ports,
          port: setup.ports[net.place],
          keys: () => _devices.map((d) => d.key),
          isPairing: () => _slowCode != null);
      if (_stopped) net.beacon?.close();
    }
    return true;
  }

  // ------------------------------------------------------------------ rhythm

  Future<void> _tick() async {
    if (_ticking || _stopped || !_awake) return;
    _ticking = true;
    try {
      _noticeSleep();
      if (_once == null && !_resting) {
        if (updater != null && DateTime.now().isAfter(_nextVersionLook)) {
          _nextVersionLook = DateTime.now().add(const Duration(seconds: 10));
          unawaited(updater!.look());
        }
        unawaited(updater?.ask());
      }
      await _look();
      if (_stopped) return;
      final now = DateTime.now();
      if (_codeEnds != null && now.isAfter(_codeEnds!)) _hideCode();
      for (final link in [..._links.values]) {
        link.tick(now);
      }
      if (_newLetters.isNotEmpty) {
        lettersChanged(_newLetters.length == 1 ? _newLetters.single : null);
        _newLetters.clear();
      }
      replica.scrub();
      for (final device in _devices) {
        // A phone calls as soon as the app is open there. Calling it all the
        // time would only empty its battery.
        if (device.mobile &&
            !setup.mobile &&
            !_restingPhones.contains(device.id) &&
            !_callBack.contains(device.id)) {
          continue;
        }
        if (_resting && _once == null && !_mayCall(device)) continue;
        if (_links.containsKey(device.id) || _dialing.contains(device.id)) continue;
        if (_ways(device).isEmpty || now.isBefore(_nextDial[device.id] ?? now)) continue;
        unawaited(_dial(device));
      }
      _settle();
    } finally {
      _ticking = false;
    }
  }

  /// This computer was asleep, so connections to phones are dead without a word, and
  /// the phones wait to be called.
  void _noticeSleep() {
    final now = DateTime.now(), before = _lastTick;
    _lastTick = now;
    if (setup.mobile || now.difference(before) < const Duration(seconds: 30)) return;
    for (final id in _restingPhones) {
      _links[id]?.close();
      _failures.remove(id);
      _nextDial.remove(id);
    }
  }

  // -------------------------------------------------------------------- rest

  /// The app is closed but stays connected to computers. Then nothing here may run by
  /// itself: a phone that is woken every second is empty by the evening.
  bool _resting = false;

  /// Connections that rest does not keep end after a moment, as in [sleep].
  final _sinceRest = Stopwatch();

  /// Whether this phone wants to be called while its app is closed. Null until the app
  /// said so, and then the computers keep what they know.
  bool? _staying;

  void stay(bool on) {
    if (_staying == on) return;
    _staying = on;
    for (final link in _links.values) {
      link.tellRest();
    }
  }

  /// The app is no longer in front, but the owner wants notes at once.
  void rest() {
    if (!setup.mobile || _stopped || _resting) return;
    _once = null;
    _sleeping?.cancel();
    final slept = !_awake;
    _awake = _resting = _staying = true;
    _sinceRest
      ..reset()
      ..start();
    if (slept) {
      _nextLook = DateTime(0);
      _nextDial.clear();
    }
    _failures.clear();
    for (final link in _links.values) {
      link.tellRest();
    }
    _timer?.cancel();
    _timer = null;
    _beat();
    _tick();
  }

  void _endRest() {
    _resting = false;
    for (final link in _links.values) {
      link.tellRest();
    }
    _beat();
  }

  /// Wi-Fi, mobile data or Tailscale came or went. A connection may be dead now.
  void networkChanged() {
    if (!_resting || _stopped) return;
    _nextLook = DateTime(0);
    _nextDial.clear();
    _failures.clear();
    for (final link in _links.values) {
      link.check();
    }
    _beat();
    _tick();
  }

  /// While resting. The second call tries all ports. A computer that is off calls this
  /// phone when it is back.
  bool _mayCall(Device device) =>
      !device.mobile && !_outdated.contains(device.id) && (_failures[device.id] ?? 0) < 2;

  /// Lets the phone sleep if everything is done, until something happens.
  void _settle() {
    if (!_resting || _once != null || _stopped) return;
    var done = _dialing.isEmpty && _answering == 0;
    for (final link in [..._links.values]) {
      if (link.isKept) {
        if (!link.isDone) done = false;
      } else if (_sinceRest.elapsed > const Duration(seconds: 5)) {
        link.close();
      } else {
        done = false;
      }
    }
    for (final device in _devices) {
      if (_ways(device).isNotEmpty && !_links.containsKey(device.id) && _mayCall(device)) {
        done = false;
      }
    }
    // Android may need a moment to give a sleeping phone its network back.
    if (!_hasNetwork && _sinceRest.elapsed < const Duration(seconds: 5)) done = false;
    if (!done) return;
    _timer?.cancel();
    _timer = null;
    _tell();
  }

  void _phoneRests(String id, bool rests) {
    if (rests ? !_restingPhones.add(id) : !_restingPhones.remove(id)) return;
    book.setResting(id, rests);
  }

  /// The app came to the front: connections from before may be dead.
  void wake() {
    _once = null;
    _wake();
  }

  void _wake() {
    _awake = true;
    _sleeping?.cancel();
    if (_resting) {
      // These were checked not long ago, and if one is dead it shows in a moment.
      _endRest();
      for (final link in _links.values) {
        link.check(const Duration(seconds: 4));
      }
    } else if (setup.mobile) {
      _dropAll();
    }
    _nextLook = DateTime(0);
    _nextDial.clear();
    _failures.clear();
    _tick();
  }

  Timer? _sleeping;

  /// The app is no longer in front. On a phone the last changes still go out,
  /// then everything stops, for the battery.
  void sleep() {
    if (!setup.mobile) return;
    if (_resting) _endRest();
    _sleeping?.cancel();
    _sleeping = Timer(const Duration(seconds: 5), () {
      _awake = false;
      _dropAll();
    });
  }

  /// The run of [syncOnce] that goes on, if any.
  Object? _once;

  static const _onceTime = Duration(seconds: 25);

  /// Exchanges notes with every device that is there, then sleeps again. For a phone
  /// whose app is not in front. Asks no server. [wake] takes over from it.
  Future<void> syncOnce() async {
    // Someone looks at the app, or did a moment ago.
    if (_stopped || _awake && !_resting && !(_sleeping?.isActive ?? false)) return;
    final run = _once = Object();
    if (_resting) {
      // Makes sure that the connections are alive, and meets the devices without one.
      networkChanged();
    } else {
      _wake();
    }
    final watch = Stopwatch()..start();
    while (_once == run && !_stopped && watch.elapsed < _onceTime && !_isDone(watch.elapsed)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (_once == run) stopOnce();
  }

  /// Ends [syncOnce] now. What is still missing comes with the next run.
  void stopOnce() {
    if (_once == null) return;
    _once = null;
    if (_resting) {
      _tick();
      return;
    }
    _awake = false;
    _dropAll();
    replica.scrub();
  }

  bool _isDone(Duration since) {
    if (_devices.isEmpty) return true;
    // Android may need a moment to give a sleeping phone its network back.
    if (!_hasNetwork) return since > const Duration(seconds: 5);
    // All, and not any: each has to know that the others are done.
    var done = true;
    for (final device in _devices) {
      if (_links[device.id] case final link?) {
        if (!link.isDone) done = false;
      } else if (_ways(device).isNotEmpty && (_failures[device.id] ?? 0) < 2) {
        // The second call tries all ports. Then nobody is there.
        done = false;
      }
    }
    return done;
  }

  void _dropAll() {
    for (final link in [..._links.values]) {
      link.close();
    }
  }

  Future<void> stop() async {
    if (_staying == true && _links.isNotEmpty) {
      // The notes get locked, so calling this phone is of no use.
      stay(false);
      await Future.any([
        Future.wait([for (final link in _links.values) link.wire.flushed()]),
        Future<void>.delayed(const Duration(milliseconds: 200)),
      ]);
    }
    _stopped = true;
    _timer?.cancel();
    _telling?.cancel();
    _sleeping?.cancel();
    _dropAll();
    await desk?.server.close();
    await _tailnet.close();
    await _home.close();
    try {
      replica.scrub();
    } finally {
      book.close();
    }
  }

  // ------------------------------------------------------------- connections

  Map<String, Object?> _meOn(_Net net) => {
        'id': book.me,
        'name': setup.name,
        'mobile': setup.mobile,
        'port': setup.ports[net.place],
        // Where else to find this device.
        if (net == _home && _tailnet.address != null)
          'tailnet': [_tailnet.address!.address, setup.ports[_tailnet.place]],
        if (net == _tailnet && _home.address != null)
          'local': [setup.shownAddress ?? _home.address!.address, setup.ports[_home.place]],
      };

  Future<Socket> _connect(_Net net, InternetAddress address, int port, {int seconds = 4}) =>
      Socket.connect(address, port,
          sourceAddress: net == _home || setup.address != null ? net.address : null,
          timeout: Duration(seconds: seconds));

  /// Calls all [ports] at once and keeps the first where the other side proves that
  /// it knows [key]. Another program may answer at the others. If none does, throws
  /// what says most: a refusal by Tailleaf, else what came from the first port.
  Future<_Found> _call(_Net net, InternetAddress address, List<int> ports, String purpose,
      FutureOr<List<int>> Function(Uint8List? salt) keyFor,
      {int seconds = 4}) {
    final found = Completer<_Found>();
    final failed = <int, (Object, StackTrace)>{};
    Future<void> one(int port) async {
      Wire? wire;
      try {
        wire = Wire(await _connect(net, address, port, seconds: seconds));
        Map<String, Object?>? said;
        if (!found.isCompleted) {
          final patience = Duration(seconds: max(8, seconds));
          if (net == _home) {
            said = await wire
                .dialSealed(_sodium, purpose, _meOn(net), keyFor)
                .timeout(patience);
          } else {
            await wire.dial({'for': purpose, ..._meOn(net)}, await keyFor(null)).timeout(patience);
          }
        }
        if (found.isCompleted) return wire.close();
        found.complete((wire: wire, address: address, port: port, net: net, said: said));
      } catch (e, trace) {
        wire?.close();
        failed[port] = (e, trace);
        if (failed.length < ports.length || found.isCompleted) return;
        final (why, where) =
            failed.values.where((f) => f.$1 is Refusal).firstOrNull ?? failed[ports.first]!;
        found.completeError(why, where);
      }
    }

    ports.forEach(one);
    return found.future;
  }

  /// The networks where [device] may be, the one where it was last first.
  List<_Net> _ways(Device device) => [
        if (_tailnet.address != null && device.address.isNotEmpty) _tailnet,
        if (_home.address != null) _home,
      ]..sort((a, b) => (b == _lastWay[device.id] ? 1 : 0) - (a == _lastWay[device.id] ? 1 : 0));

  final _lastWay = <String, _Net>{};

  Future<_Found> _find(Device device) async {
    (Object, StackTrace)? why;
    for (final net in _ways(device)) {
      try {
        return await (net == _home ? _findAtHome(device) : _findOnTailnet(device));
      } catch (e, trace) {
        if (why == null || e is Refusal) why = (e, trace);
      }
    }
    if (why == null) throw const SocketException('No network');
    Error.throwWithStackTrace(why.$1, why.$2);
  }

  /// Asks the whole network, because the address may be another one each day. Some
  /// networks do not pass such questions on, so the last address is tried as well.
  Future<_Found> _findAtHome(Device device) async {
    List<int> key(Uint8List? _) => device.key;
    final place = (await search(_local!, setup.ports, key: device.key)).firstOrNull;
    if (place != null) return _call(_home, place.address, [place.port], 'notes', key, seconds: 3);
    final last = device.local;
    final address = last == null ? null : InternetAddress(last.address);
    if (address == null || !_local!.contains(address)) {
      throw const SocketException('Not in this network');
    }
    final all = (_failures[device.id] ?? 0) % 5 == 1;
    return _call(
        _home, address, all ? {last!.port, ...setup.ports}.toList() : [last!.port], 'notes', key,
        seconds: 3);
  }

  /// Calls [device] where it was last. It may have had to move to another port since,
  /// and cannot tell a phone. So the second try looks at all of them, and then every
  /// fifth, because most of the time the other device is just off.
  Future<_Found> _findOnTailnet(Device device) async {
    final address = InternetAddress(device.address);
    List<int> key(Uint8List? _) => device.key;
    final all = {device.port, ...setup.ports}.toList();
    if ((_failures[device.id] ?? 0) % 5 == 1) return _call(_tailnet, address, all, 'notes', key);
    try {
      return await _call(_tailnet, address, [device.port], 'notes', key);
    } on SocketException {
      rethrow;
    } on Refusal {
      rethrow;
    } catch (_) {
      // Another program has that port now, so the device is on and somewhere else.
      return _call(_tailnet, address, all, 'notes', key);
    }
  }

  Future<void> _dial(Device device) async {
    _dialing.add(device.id);
    try {
      final found = await _find(device);
      if (found.said case final said? when said['id'] != device.id) {
        found.wire.close();
        throw const SocketException('Somebody else');
      }
      _failures.remove(device.id);
      _dialing.remove(device.id);
      // It may have been removed, or paired again with another key, meanwhile.
      final now = _devices.where((d) => d.id == device.id).firstOrNull;
      if (now != null && !_stopped) {
        _lastWay[device.id] = found.net;
        final next = found.net == _tailnet
            ? now.change(port: found.port)
            : _alsoAt(now, found.said!)
                .change(local: (address: found.address.address, port: found.port));
        if (next.port != now.port || next.local != now.local || next.address != now.address) {
          _putDevice(next);
        }
      }
      _use(device, found.wire, found.net, dialed: true);
    } catch (e) {
      final failures = _failures[device.id] = (_failures[device.id] ?? 0) + 1;
      final int wait;
      if (setup.mobile) {
        // A phone is only awake while someone looks at it, so it tries often.
        wait = failures > 30 ? 15 : 2;
      } else if (device.mobile) {
        // Each call wakes the phone, if it can hear it.
        wait = const [3, 10, 60, 300, 600][min(failures, 5) - 1];
      } else {
        wait = failures < 5 ? 3 : 15;
      }
      _nextDial[device.id] = DateTime.now().add(Duration(seconds: wait));
      var problem = e is WireException ? e.message : null;
      if (problem == _sleeps) {
        problem = null;
        _phoneRests(device.id, false);
      }
      if (problem != _problems[device.id]) {
        if (problem == null) {
          _problems.remove(device.id);
        } else {
          _problems[device.id] = problem;
        }
        _tell();
      }
    } finally {
      _dialing.remove(device.id);
      _callBack.remove(device.id);
    }
  }

  /// [device] with the address that it has in the other network.
  Device _alsoAt(Device device, Map<String, Object?> hello) {
    var now = device;
    if (hello['tailnet'] case [final String address, final int port]) {
      final bytes = InternetAddress.tryParse(address)?.rawAddress;
      if (bytes != null && bytes.length == 4 && bytes[0] == 100 && bytes[1] & 0xC0 == 64) {
        now = now.change(address: address, port: port);
      }
    }
    if (hello['local'] case [final String address, final int port]
        when InternetAddress.tryParse(address)?.type == InternetAddressType.IPv4) {
      now = now.change(local: (address: address, port: port));
    }
    return now;
  }

  Future<void> _accept(Socket socket) async {
    if (!_isNear(socket.remoteAddress) || _answering >= 8) {
      socket.destroy();
      return;
    }
    _answering++;
    final wire = Wire(socket);
    try {
      PairingCode? code;
      final hello = await wire.answer((hello) {
        if (hello['for'] == 'pairing') {
          code = _code;
          if (code == null) {
            throw const WireException('That code is no longer valid. Show a new one.');
          }
          return _pairingKey(code!);
        }
        final device = _devices.where((d) => d.id == hello['id']).firstOrNull;
        if (device == null) {
          throw const WireException('The other device no longer knows this one. Pair them again.');
        }
        if (!_awake) throw const WireException(_sleeps);
        return device.key;
      }, onWrongKey: () {
        if (code != null && ++_tries >= _codeTries) _hideCode();
      }).timeout(const Duration(seconds: 8));
      if (code != null) {
        // Works once.
        if (code != _code) throw const WireException('That code was used already.');
        _hideCode();
        await _givePairing(wire, hello, _tailnet);
      } else {
        final device = _devices.firstWhere((d) => d.id == hello['id']);
        _use(_updated(device, hello, socket.remoteAddress, _tailnet), wire, _tailnet,
            dialed: false);
      }
    } catch (_) {
      await wire.flushed();
      wire.close();
    } finally {
      _answering--;
    }
  }

  /// The same where nothing is encrypted yet. Who calls is only known once it proved it.
  Future<void> _acceptSealed(Socket socket) async {
    if (!(_local?.contains(socket.remoteAddress) ?? false) || _answering >= 8) {
      socket.destroy();
      return;
    }
    _answering++;
    final wire = Wire(socket);
    try {
      PairingCode? code;
      Device? device;
      final hello = await wire.answerSealed(_sodium, (purpose, proves) {
        if (purpose == 'pairing') {
          final slow = _slowCode;
          if (_code == null || slow == null) {
            throw const WireException('That code is no longer valid. Show a new one.');
          }
          if (!proves(slow.key)) {
            if (++_tries >= _codeTries) _hideCode();
            throw const WireException('That code is not right.');
          }
          code = _code;
          // Works once.
          _hideCode();
          return slow.key;
        }
        device = _devices.where((d) => proves(d.key)).firstOrNull;
        if (purpose != 'notes' || device == null) {
          throw const WireException('The other device no longer knows this one. Pair them again.');
        }
        if (!_awake) throw const WireException(_sleeps);
        return device!.key;
      }, me: _meOn(_home), salt: _slowCode?.salt).timeout(const Duration(seconds: 15));
      if (hello['id'] == book.me || device != null && hello['id'] != device!.id) {
        throw const WireException('That is another device.');
      }
      if (code != null) {
        await _givePairing(wire, hello, _home);
      } else {
        _use(_updated(device!, hello, socket.remoteAddress, _home), wire, _home, dialed: false);
      }
    } catch (_) {
      await wire.flushed();
      wire.close();
    } finally {
      _answering--;
    }
  }

  Device _updated(
      Device device, Map<String, Object?> hello, InternetAddress address, _Net net) {
    final port = hello['port']! as int;
    var now = _alsoAt(device, hello).change(name: hello['name'] as String?);
    now = net == _tailnet
        ? now.change(port: port, address: address.address)
        : now.change(local: (address: address.address, port: port));
    _lastWay[device.id] = net;
    _putDevice(now);
    return now;
  }

  /// Whether this device joins what was changed on both. Computers do it for
  /// phones, which saves battery. Otherwise the ids decide.
  bool _joinsWith(Device other) => setup.mobile == other.mobile
      ? book.me.compareTo(other.id) < 0
      : !setup.mobile;

  bool _waits() => _links.values.any((link) => !link.session.joins);

  void _use(Device device, Wire wire, _Net net, {required bool dialed}) {
    if (_stopped || _devices.every((d) => d.id != device.id)) return wire.close();
    final old = _links[device.id];
    if (old != null) {
      // Both called at once: both keep the call of the smaller id.
      // A device that has a connection does not call. If it calls much later, it has lost
      // the old one and this one has not noticed.
      final keepNew = old.dialed == dialed ||
          old.age.elapsed > const Duration(seconds: 15) ||
          dialed == book.me.compareTo(device.id) < 0;
      if (!keepNew) return wire.close();
      old.close();
    }
    _problems.remove(device.id);
    if (net == _home && setup.mobile && !device.mobile && !_metHere) {
      _metHere = true;
      _nextLook = DateTime(0);
    }
    final link = _links[device.id] = _Link(this, device, wire, net, dialed: dialed);
    link.run();
    if (_resting) _beat();
    _tell();
  }

  void _lost(_Link link) {
    final id = link.device.id;
    if (_links[id] != link) return;
    _links.remove(id);
    if (_stopped) return;
    final device = _devices.where((d) => d.id == id).firstOrNull;
    if (device != null) _putDevice(device.change(seen: DateTime.now()));
    // At once if it worked for a while, as when a phone changes networks.
    final wait = link.age.elapsed > const Duration(seconds: 5) ? 0 : 1;
    _nextDial[id] = DateTime.now().add(Duration(seconds: wait));
    if (_resting) _beat();
    if (wait == 0) unawaited(_tick());
    _tell();
  }

  // ----------------------------------------------------------------- pairing

  static List<int> _pairingKey(PairingCode code) =>
      Hmac(sha256, code.secret).convert(utf8.encode('tailleaf pairing')).bytes;

  /// The same for a network that is not encrypted. Someone who pretends to be the other
  /// device gets something to try all codes on, so each try has to take long.
  static Future<Uint8List> _slowKey(Uint8List secret, Uint8List salt) => Isolate.run(() {
        final sodium = loadSodium();
        final key = sodium.crypto.pwhash.callRaw(
          outLen: 32,
          password: Int8List.sublistView(secret),
          salt: salt,
          opsLimit: 3,
          memLimit: 64 << 20,
          alg: CryptoPwhashAlgorithm.argon2id13,
        );
        final bytes = key.extractBytes();
        key.dispose();
        return bytes;
      });

  /// Someone looks at the sync screen, so the network has to be ready.
  Future<void> openPairing() async {
    _pairing = true;
    while (_ticking) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    if (!_listens || _home.server == null) _nextLook = DateTime(0);
    await _tick();
    _tell();
  }

  void closePairing() {
    _pairing = false;
    _hideCode();
    _nextLook = DateTime(0);
  }

  /// Shows a code for another device to type in.
  Future<void> showCode() async {
    if (!_listens) throw VaultException(_bindProblem ?? _noNetwork);
    final net = _tailnet.server != null ? _tailnet : _home;
    final address =
        setup.shownAddress == null ? net.address! : InternetAddress(setup.shownAddress!);
    final code = PairingCode.make(address, net.place);
    ({Uint8List salt, List<int> key})? slow;
    if (_home.server != null) {
      final salt = randomBytes(16);
      slow = (salt: salt, key: await _slowKey(code.secret, salt));
      if (_stopped || !_pairing) return;
    }
    _slowCode = slow;
    _code = code;
    _codeEnds = DateTime.now().add(_codeTime);
    _tries = 0;
    _tell();
  }

  void _hideCode() {
    if (_code == null) return;
    _code = null;
    _slowCode = null;
    _codeEnds = null;
    _tell();
  }

  void hideCode() => _hideCode();

  static const _noNetwork =
      'This device is in no network that Tailleaf may use. Connect Tailscale, or use this network.';

  Future<void> _givePairing(Wire wire, Map<String, Object?> hello, _Net net) async {
    final key = randomBytes(32);
    // Saved first. If the answer gets lost, trying again replaces it.
    _putDevice(_deviceFrom(hello, key, wire.socket.remoteAddress, net));
    wire.send((values: {..._meOn(net), 'key': base64Encode(key)}, bytes: null));
    await wire.flushed();
    // The other side closes the connection when it has saved the key.
    await wire.read().timeout(const Duration(seconds: 5));
    wire.close();
  }

  Device _deviceFrom(
      Map<String, Object?> hello, Uint8List key, InternetAddress address, _Net net) {
    final port = hello['port']! as int, isHome = net == _home;
    return _alsoAt(
      Device(
        id: hello['id']! as String,
        name: hello['name']! as String,
        mobile: hello['mobile']! as bool,
        key: key,
        address: isHome ? '' : address.address,
        port: port,
        local: isHome ? (address: address.address, port: port) : null,
      ),
      hello,
    );
  }

  Completer<Never>? _stopEntering;

  /// Gives up on [enterCode], which then fails at once.
  void cancelEntering() {
    final stop = _stopEntering;
    if (stop == null || stop.isCompleted) return;
    stop.completeError(const VaultException('Pairing was cancelled.'));
  }

  /// Pairs with the device that shows [text]. Returns its name.
  Future<String> enterCode(String text) async {
    final code = PairingCode.read(text);
    if (code == null) throw const VaultException('That is not a complete code.');
    if (!_hasNetwork) throw const VaultException(_noNetwork);
    for (final net in [_tailnet, _home]) {
      if (net.server != null &&
          code.address(net.address!) == net.address &&
          code.portStep == net.place & 3) {
        throw const VaultException('That is the code of this device. Type it on the other one.');
      }
    }
    Wire? wire;
    final stop = _stopEntering = Completer<Never>()..future.ignore();
    Future<T> orStop<T>(Future<T> work) => Future.any([work, stop.future]);
    try {
      final call = _callWith(code, () => stop.isCompleted);
      call.then((found) {
        if (stop.isCompleted) found.wire.close();
      }).ignore();
      final found = await orStop(call);
      wire = found.wire;
      final answer = (await orStop(wire.read().timeout(const Duration(seconds: 8)))).values;
      final device =
          _deviceFrom(answer, base64Decode(answer['key']! as String), found.address, found.net);
      _links[device.id]?.close();
      _putDevice(device);
      wire.send((values: {'t': 'saved'}, bytes: null));
      await wire.flushed();
      _nextDial.remove(device.id);
      _failures.remove(device.id);
      unawaited(_dial(device));
      return device.name;
    } on WireException catch (e) {
      throw VaultException(e.message);
    } on SocketException {
      throw const VaultException(
          'The other device was not found. Check the code. Both devices need Tailscale, or both '
          'have to be in the same network and use it.');
    } on TimeoutException {
      throw const VaultException('The other device did not answer. Try again.');
    } finally {
      wire?.close();
    }
  }

  /// Calls the device that shows [code]. The address in there is the one in the tailnet, if
  /// that device has one. So at home everybody is asked first who shows a code.
  Future<_Found> _callWith(PairingCode code, bool Function() isStopped) async {
    (Object, StackTrace)? why;
    final ports = [
      for (final (place, port) in setup.ports.indexed)
        if (place & 3 == code.portStep) port,
    ];
    Future<_Found?> attempt(_Net net, InternetAddress address, List<int> ports) async {
      try {
        return await _call(
            net, address, ports, 'pairing',
            (salt) {
              if (net == _tailnet) return _pairingKey(code);
              if (salt == null) throw const Refusal('That code is no longer valid. Show a new one.');
              return _slowKey(code.secret, salt);
            },
            seconds: 8);
      } catch (e, trace) {
        if (why == null || e is Refusal) why = (e, trace);
        return null;
      }
    }

    if (_home.address case final mine?) {
      final network = _local!;
      final places = await search(network, setup.ports);
      for (final place in places) {
        if (isStopped()) break;
        if (await attempt(_home, place.address, [place.port]) case final found?) return found;
      }
      final address = code.address(mine);
      if (places.isEmpty && network.contains(address) && !isStopped()) {
        if (await attempt(_home, address, ports) case final found?) return found;
      }
    }
    if (_tailnet.address case final mine? when !isStopped()) {
      if (await attempt(_tailnet, code.address(mine), ports) case final found?) return found;
    }
    if (why == null) throw const SocketException('Not found');
    Error.throwWithStackTrace(why!.$1, why!.$2);
  }

  /// Ends the pairing. The notes stay on both devices.
  void remove(String id) {
    book.removeDevice(id);
    _devices = book.devices();
    if (_devices.isEmpty) _nextLook = DateTime(0);
    _problems.remove(id);
    _restingPhones.remove(id);
    _outdated.remove(id);
    _lastWay.remove(id);
    _callBack.remove(id);
    _links.remove(id)?.close();
    _tell();
  }
}

typedef _Found = ({
  Wire wire,
  InternetAddress address,
  int port,
  _Net net,
  Map<String, Object?>? said,
});

/// A network that this device is in, and where it can be called there.
class _Net {
  InternetAddress? address;
  ServerSocket? server;
  Beacon? beacon;
  String? problem;

  /// The place of the port in use among [SyncSetup.ports].
  int place = 0;

  Future<void> close() async {
    final old = server;
    server = null;
    problem = null;
    beacon?.close();
    beacon = null;
    await old?.close();
  }
}

/// A working connection to a paired device.
class _Link {
  _Link(this.engine, this.device, this.wire, this.net, {required this.dialed});

  final SyncEngine engine;
  final Device device;
  final Wire wire;
  final _Net net;
  final bool dialed;

  late final session = PeerSession(
    engine.replica,
    device,
    joins: engine._joinsWith(device),
    send: _send,
    room: _room,
    waits: engine._waits,
    onNotes: engine.onNotes,
    onPicture: (name) => engine._gotPicture(name, device.id),
    onUnclaimed: engine._askForPictures,
    onProgress: _progress,
    onMet: _met,
    onShare: engine.desk == null || !device.mobile ? null : engine._answerShare,
    onShared: engine._tell,
    letters: engine.letters,
    onLetters: (box) => engine._gotLetters(box, device.id),
  );

  final age = Stopwatch()..start();
  final _sinceSent = Stopwatch()..start();
  Stopwatch? _waiting;
  DateTime? _again;
  int _shown = -1;
  bool _compared = false;
  bool _closed = false;

  /// Since something other than a ping or its answer went over the wire.
  final _quiet = Stopwatch()..start();
  int _pings = 0;
  int _pongs = 0;

  /// The number of the ping that was sent after everything else.
  int? _lastPing;

  void _send(Message message) {
    _sinceSent.reset();
    if (message.values['t'] == 'ping') {
      if (_pings++ == _pongs) {
        _asked
          ..reset()
          ..start();
      }
      if (_otherRests) {
        _patience = const Duration(seconds: 60);
      } else if (engine._resting) {
        // It answers in order, and may have many notes to write first.
        _patience ??= Duration(seconds: _sinceAsked > 5 ? 30 : 10);
      }
      _sinceAsked = 0;
    } else if (message.values['t'] != 'pong') {
      _sinceAsked++;
      _stir();
    }
    wire.send(message);
  }

  void _stir() {
    _quiet.reset();
    _lastPing = null;
    if (engine._resting) engine._beat();
  }

  /// The phone at the other end has its app closed and only answers.
  bool _otherRests = false;

  /// Whether the other device knows phones that rest. Null until it said so.
  bool? _stays;

  void _met(bool stays) {
    _stays = stays;
    if (engine.desk case final desk? when device.mobile && desk.shared.isNotEmpty) {
      session.tellShared(desk.shared);
    }
    if (device.mobile) return;
    if (stays ? engine._outdated.remove(device.id) : engine._outdated.add(device.id)) {
      engine._tell();
    }
    tellRest();
  }

  /// Tells a computer whether this phone rests.
  void tellRest() {
    if (!engine.setup.mobile || device.mobile || _stays != true) return;
    // Nothing was heard for minutes, and that was right.
    wire.sinceHeard.reset();
    _send((values: {'t': 'rest', 'on': engine._resting, 'call': ?engine._staying}, bytes: null));
  }

  /// Whether a phone that rests keeps this connection. Phones that call it are in use.
  bool get isKept => !dialed && device.mobile || !device.mobile && (_stays ?? true);

  /// Since the first ping without an answer.
  final _asked = Stopwatch();

  /// How long that answer may take. Null if [SyncEngine._dead] is enough.
  Duration? _patience;
  int _sinceAsked = 0;

  /// Asks whether the other device is still there.
  void check([Duration patience = const Duration(seconds: 10)]) {
    _lastPing = null;
    _patience = patience;
    isDone;
  }

  bool get _isLost =>
      _pongs < _pings &&
      _patience != null &&
      _asked.elapsed > _patience! &&
      wire.sinceHeard.elapsed > _patience!;

  /// Whether both have everything. Notes on the wire do not count as arrived: the
  /// other device answers in order, so it has them when it answers a later ping.
  bool get isDone {
    // The next connection tries again.
    if (session.problem != null) return true;
    if (!session.compared || !session.isIdle || session.isWaiting) return false;
    if (_lastPing == null) {
      _send((values: {'t': 'ping'}, bytes: null));
      _lastPing = _pings;
    }
    return _pongs >= _lastPing! && _quiet.elapsed > const Duration(milliseconds: 300);
  }

  Future<void> _room() async {
    // Lets typing and searching have a turn between two notes.
    await Future<void>.delayed(Duration.zero);
    await wire.flushed();
  }

  void _progress() {
    // Once a second is enough while many notes arrive.
    final left = session.left;
    final compared = session.compared;
    if (compared == _compared &&
        (left == _shown || left > 0 && _shown > 0 && left % 25 != 0)) {
      return;
    }
    _shown = left;
    _compared = compared;
    engine._tell();
  }

  Future<void> run() async {
    session.start();
    engine.updater?.connected(_send);
    final busy = Stopwatch()..start();
    try {
      while (true) {
        final message = await wire.read();
        // More may have arrived already. The next connection brings it again.
        if (_closed) return;
        if (message.values['t'] == 'ping') {
          _send((values: {'t': 'pong'}, bytes: null));
        } else if (message.values['t'] == 'rest') {
          _otherRests = message.values['on'] == true;
          _patience = null;
          if (message.values['call'] case final bool call) engine._phoneRests(device.id, call);
        } else if ((message.values['t']! as String).startsWith('update')) {
          engine.updater?.receive(_send, message);
        } else {
          if (message.values['t'] == 'pong') {
            if (++_pongs == _pings) _patience = null;
          } else {
            _stir();
          }
          session.receive(message);
          // Many notes may be here already. Timers and the app get a turn now and
          // then, so that notes and progress show before the last one is in.
          if (busy.elapsedMilliseconds > 100) {
            await Future<void>.delayed(Duration.zero);
            busy.reset();
          }
        }
      }
    } catch (_) {
      // Gone, or it sent nonsense. Either way a new connection starts afresh.
    }
    close();
  }

  void tick(DateTime now) {
    if (_isLost) return close();
    if ((_otherRests || engine._resting) &&
        !isDone &&
        _pongs == _pings &&
        _quiet.elapsed > SyncEngine._dead &&
        wire.sinceHeard.elapsed > SyncEngine._dead) {
      // It owes something else than an answer to a ping.
      return close();
    }
    if (_otherRests) {
      if (_sinceSent.elapsed > engine.setup.heartbeat) _send((values: {'t': 'ping'}, bytes: null));
    } else if (!engine._resting) {
      if (wire.sinceHeard.elapsed > SyncEngine._dead) return close();
      if (_sinceSent.elapsed > SyncEngine._silence) _send((values: {'t': 'ping'}, bytes: null));
    }
    if (session.isWaiting) {
      _waiting ??= Stopwatch()..start();
      if (_waiting!.elapsed > const Duration(seconds: 3)) {
        _waiting = null;
        session.stopWaiting();
      }
    } else {
      _waiting = null;
    }
    if (session.problem != null) {
      // For example a file that another program holds. It may be free by now.
      _again ??= now.add(const Duration(seconds: 20));
      if (now.isAfter(_again!)) {
        _again = null;
        session.start();
        engine._tell();
      }
    }
  }

  void close() {
    _closed = true;
    session.close();
    wire.close();
    engine.updater?.lost(_send);
    engine._lost(this);
  }
}
