import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../update/updater.dart';
import '../vault/key_file.dart';
import '../vault/picture_name.dart';
import '../vault/vault.dart';
import 'letters.dart';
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
    this.ports = usualPorts,
    this.update,
    this.boxes,
    this.asleep = false,
  });

  final String bookFile;

  /// What other devices call this one.
  final String name;
  final bool mobile;

  /// Only for tests on one computer. Otherwise the Tailscale address is used.
  final String? address;

  /// What others have to call to reach [address], if that differs.
  final String? shownAddress;

  /// Where this device can be called: the first of these that is free. The others
  /// must know the same ones, in the same order.
  final List<int> ports;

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
}

/// Finds the paired devices, keeps connections to them and pairs new ones.
///
/// It only ever listens on the Tailscale address and only talks to addresses of
/// the same network. It calls no server; only [updater] may ask one for new versions.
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
    if (setup.update case final update?) updater = Updater(update, onChange: _tell);
    _tick();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  static const _silence = Duration(seconds: 12);
  static const _dead = Duration(seconds: 30);
  static const _codeTime = Duration(minutes: 10);
  static const _codeTries = 5;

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
  DateTime _nextVersionLook = DateTime(0);
  late final Timer _timer;
  late List<Device> _devices;

  final _links = <String, _Link>{};
  final _dialing = <String>{};
  final _nextDial = <String, DateTime>{};
  final _failures = <String, int>{};
  final _problems = <String, String>{};
  int _answering = 0;

  ServerSocket? _server;
  InternetAddress? _address;

  /// The place of the port in use among [SyncSetup.ports].
  int _place = 0;
  DateTime _nextLook = DateTime(0);
  String? _bindProblem;
  bool _pairing = false;
  late bool _awake = !setup.asleep;
  bool _stopped = false;
  bool _ticking = false;

  PairingCode? _code;
  DateTime? _codeEnds;
  int _tries = 0;

  // ------------------------------------------------------------------- state

  Timer? _telling;

  void _tell() => _telling ??= Timer(const Duration(milliseconds: 60), () {
        _telling = null;
        if (!_stopped) onState(state);
      });

  SyncState get state => SyncState(
        network: _address != null,
        problem: _bindProblem,
        code: _code?.toString(),
        codeEnds: _codeEnds,
        update: updater?.state,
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
    if (setup.address != null) return InternetAddress(setup.address!);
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

  bool _isNear(InternetAddress other) {
    final a = _address?.rawAddress, b = other.rawAddress;
    return a != null && b.length == 4 && a[0] == b[0] && a[1] & 0xC0 == b[1] & 0xC0;
  }

  Future<void> _look() async {
    final now = DateTime.now();
    if (now.isBefore(_nextLook)) return;
    // Looking is cheap but not free: seldom while all is well.
    _nextLook = now.add(Duration(seconds: _links.isNotEmpty ? 60 : (_server == null ? 2 : 10)));
    InternetAddress? found;
    if (_pairing || _devices.isNotEmpty) {
      try {
        found = await _findAddress();
      } on SocketException {
        return;
      }
    }
    if (_stopped || found == _address && (_server != null || found == null)) return;
    await _server?.close();
    _server = null;
    _address = found;
    _bindProblem = null;
    for (var place = 0; found != null && place < setup.ports.length; place++) {
      try {
        final server = await ServerSocket.bind(found, setup.ports[place]);
        if (_stopped) {
          await server.close();
          return;
        }
        _server = server;
        _place = place;
        server.listen(_accept, onError: (_) => _forgetServer(), onDone: _forgetServer);
        break;
      } on SocketException {
        // Taken, for example by a second window.
      }
    }
    if (found != null && _server == null) {
      _bindProblem = 'Other programs use the ports that Tailleaf needs.';
    }
    if (_address == null) _hideCode();
    _nextDial.clear();
    _failures.clear();
    _tell();
  }

  void _forgetServer() {
    _server = null;
    _nextLook = DateTime(0);
  }

  // ------------------------------------------------------------------ rhythm

  Future<void> _tick() async {
    if (_ticking || _stopped || !_awake) return;
    _ticking = true;
    try {
      if (_once == null) {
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
        if (device.mobile && !setup.mobile) continue;
        if (_links.containsKey(device.id) || _dialing.contains(device.id)) continue;
        if (_address == null || now.isBefore(_nextDial[device.id] ?? now)) continue;
        unawaited(_dial(device));
      }
    } finally {
      _ticking = false;
    }
  }

  /// The app came to the front: connections from before may be dead.
  void wake() {
    _once = null;
    _wake();
  }

  void _wake() {
    _awake = true;
    _sleeping?.cancel();
    if (setup.mobile) _dropAll();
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
    if (_stopped || _awake && !(_sleeping?.isActive ?? false)) return;
    final run = _once = Object();
    _wake();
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
    _awake = false;
    _dropAll();
    replica.scrub();
  }

  bool _isDone(Duration since) {
    if (_devices.isEmpty) return true;
    // Android may need a moment to give a sleeping phone its network back.
    if (_address == null) return since > const Duration(seconds: 5);
    // All, and not any: each has to know that the others are done.
    var done = true;
    for (final device in _devices) {
      if (_links[device.id] case final link?) {
        if (!link.isDone) done = false;
      } else if ((_failures[device.id] ?? 0) < 2) {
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
    _stopped = true;
    _timer.cancel();
    _telling?.cancel();
    _sleeping?.cancel();
    _dropAll();
    await _server?.close();
    try {
      replica.scrub();
    } finally {
      book.close();
    }
  }

  // ------------------------------------------------------------- connections

  Map<String, Object?> get _me => {
        'id': book.me,
        'name': setup.name,
        'mobile': setup.mobile,
        'port': setup.ports[_place],
      };

  Future<Socket> _connect(InternetAddress address, int port, {int seconds = 4}) =>
      Socket.connect(address, port,
          sourceAddress: setup.address == null ? null : _address,
          timeout: Duration(seconds: seconds));

  /// Calls all [ports] at once and keeps the first where the other side proves that
  /// it knows [key]. Another program may answer at the others. If none does, throws
  /// what says most: a refusal by Tailleaf, else what came from the first port.
  Future<({Wire wire, int port})> _call(
      InternetAddress address, List<int> ports, Map<String, Object?> hello, List<int> key,
      {int seconds = 4}) {
    final found = Completer<({Wire wire, int port})>();
    final failed = <int, (Object, StackTrace)>{};
    Future<void> one(int port) async {
      Wire? wire;
      try {
        wire = Wire(await _connect(address, port, seconds: seconds));
        if (!found.isCompleted) await wire.dial(hello, key).timeout(const Duration(seconds: 8));
        if (found.isCompleted) return wire.close();
        found.complete((wire: wire, port: port));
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

  /// Calls [device] where it was last. It may have had to move to another port since,
  /// and cannot tell a phone. So the second try looks at all of them, and then every
  /// fifth, because most of the time the other device is just off.
  Future<({Wire wire, int port})> _find(Device device) async {
    final address = InternetAddress(device.address);
    final hello = {'for': 'notes', ..._me};
    final all = {device.port, ...setup.ports}.toList();
    if ((_failures[device.id] ?? 0) % 5 == 1) return _call(address, all, hello, device.key);
    try {
      return await _call(address, [device.port], hello, device.key);
    } on SocketException {
      rethrow;
    } on Refusal {
      rethrow;
    } catch (_) {
      // Another program has that port now, so the device is on and somewhere else.
      return _call(address, all, hello, device.key);
    }
  }

  Future<void> _dial(Device device) async {
    _dialing.add(device.id);
    try {
      final (:wire, :port) = await _find(device);
      _failures.remove(device.id);
      _dialing.remove(device.id);
      // It may have been removed, or paired again with another key, meanwhile.
      final now = _devices.where((d) => d.id == device.id).firstOrNull;
      if (now != null && now.port != port && !_stopped) _putDevice(now.change(port: port));
      _use(device, wire, dialed: true);
    } catch (e) {
      final failures = _failures[device.id] = (_failures[device.id] ?? 0) + 1;
      // A phone is only awake while someone looks at it, so it tries often.
      final wait = setup.mobile ? 2 : (failures < 5 ? 3 : 15);
      _nextDial[device.id] = DateTime.now().add(Duration(seconds: failures > 30 ? 15 : wait));
      final problem = e is WireException ? e.message : null;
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
    }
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
        return device.key;
      }, onWrongKey: () {
        if (code != null && ++_tries >= _codeTries) _hideCode();
      }).timeout(const Duration(seconds: 8));
      if (code != null) {
        // Works once.
        if (code != _code) throw const WireException('That code was used already.');
        _hideCode();
        await _givePairing(wire, hello);
      } else {
        final device = _devices.firstWhere((d) => d.id == hello['id']);
        _use(_updated(device, hello, socket.remoteAddress), wire, dialed: false);
      }
    } catch (_) {
      await wire.flushed();
      wire.close();
    } finally {
      _answering--;
    }
  }

  Device _updated(Device device, Map<String, Object?> hello, InternetAddress address) {
    final now = device.change(
        name: hello['name'] as String?, port: hello['port'] as int?, address: address.address);
    _putDevice(now);
    return now;
  }

  /// Whether this device joins what was changed on both. Computers do it for
  /// phones, which saves battery. Otherwise the ids decide.
  bool _joinsWith(Device other) => setup.mobile == other.mobile
      ? book.me.compareTo(other.id) < 0
      : !setup.mobile;

  bool _waits() => _links.values.any((link) => !link.session.joins);

  void _use(Device device, Wire wire, {required bool dialed}) {
    if (_stopped || _devices.every((d) => d.id != device.id)) return wire.close();
    final old = _links[device.id];
    if (old != null) {
      // Both called at once: both keep the call of the smaller id.
      final keepNew = old.dialed == dialed || dialed == book.me.compareTo(device.id) < 0;
      if (!keepNew) return wire.close();
      old.close();
    }
    _problems.remove(device.id);
    final link = _links[device.id] = _Link(this, device, wire, dialed: dialed);
    link.run();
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
    if (wait == 0) unawaited(_tick());
    _tell();
  }

  // ----------------------------------------------------------------- pairing

  static List<int> _pairingKey(PairingCode code) =>
      Hmac(sha256, code.secret).convert(utf8.encode('tailleaf pairing')).bytes;

  /// Someone looks at the sync screen, so the network has to be ready.
  Future<void> openPairing() async {
    _pairing = true;
    while (_ticking) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    if (_server == null) _nextLook = DateTime(0);
    await _tick();
    _tell();
  }

  void closePairing() {
    _pairing = false;
    _hideCode();
    if (_devices.isEmpty) _nextLook = DateTime(0);
  }

  /// Shows a code for another device to type in.
  void showCode() {
    if (_server == null) {
      throw VaultException(_bindProblem ?? 'Tailscale is not connected on this device.');
    }
    final address =
        setup.shownAddress == null ? _address! : InternetAddress(setup.shownAddress!);
    _code = PairingCode.make(address, _place);
    _codeEnds = DateTime.now().add(_codeTime);
    _tries = 0;
    _tell();
  }

  void _hideCode() {
    if (_code == null) return;
    _code = null;
    _codeEnds = null;
    _tell();
  }

  void hideCode() => _hideCode();

  Future<void> _givePairing(Wire wire, Map<String, Object?> hello) async {
    final key = randomBytes(32);
    // Saved first. If the answer gets lost, trying again replaces it.
    _putDevice(_deviceFrom(hello, key, wire.socket.remoteAddress));
    wire.send((values: {..._me, 'key': base64Encode(key)}, bytes: null));
    await wire.flushed();
    // The other side closes the connection when it has saved the key.
    await wire.read().timeout(const Duration(seconds: 5));
    wire.close();
  }

  Device _deviceFrom(Map<String, Object?> hello, Uint8List key, InternetAddress address) => Device(
        id: hello['id']! as String,
        name: hello['name']! as String,
        mobile: hello['mobile']! as bool,
        key: key,
        address: address.address,
        port: hello['port']! as int,
      );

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
    final mine = _address;
    if (mine == null) throw const VaultException('Tailscale is not connected on this device.');
    final address = code.address(mine);
    if (address == mine && code.portStep == _place & 3 && _server != null) {
      throw const VaultException('That is the code of this device. Type it on the other one.');
    }
    Wire? wire;
    final stop = _stopEntering = Completer<Never>()..future.ignore();
    Future<T> orStop<T>(Future<T> work) => Future.any([work, stop.future]);
    try {
      final ports = [
        for (final (place, port) in setup.ports.indexed)
          if (place & 3 == code.portStep) port,
      ];
      final hello = {'for': 'pairing', ..._me};
      final call = _call(address, ports, hello, _pairingKey(code), seconds: 8);
      call.then((found) {
        if (stop.isCompleted) found.wire.close();
      }).ignore();
      wire = (await orStop(call)).wire;
      final answer = (await orStop(wire.read().timeout(const Duration(seconds: 8)))).values;
      final device = _deviceFrom(answer, base64Decode(answer['key']! as String), address);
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
          'The other device was not found. Check the code, and that Tailscale is connected on both.');
    } on TimeoutException {
      throw const VaultException('The other device did not answer. Try again.');
    } finally {
      wire?.close();
    }
  }

  /// Ends the pairing. The notes stay on both devices.
  void remove(String id) {
    book.removeDevice(id);
    _devices = book.devices();
    if (_devices.isEmpty) _nextLook = DateTime(0);
    _problems.remove(id);
    _links.remove(id)?.close();
    _tell();
  }
}

/// A working connection to a paired device.
class _Link {
  _Link(this.engine, this.device, this.wire, {required this.dialed});

  final SyncEngine engine;
  final Device device;
  final Wire wire;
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
      _pings++;
    } else if (message.values['t'] != 'pong') {
      _stir();
    }
    wire.send(message);
  }

  void _stir() {
    _quiet.reset();
    _lastPing = null;
  }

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
        } else if ((message.values['t']! as String).startsWith('update')) {
          engine.updater?.receive(_send, message);
        } else {
          message.values['t'] == 'pong' ? _pongs++ : _stir();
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
    if (wire.sinceHeard.elapsed > SyncEngine._dead) return close();
    if (_sinceSent.elapsed > SyncEngine._silence) _send((values: {'t': 'ping'}, bytes: null));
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
