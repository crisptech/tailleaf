import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'wire.dart' show randomBytes, sameSecret;

/// A network at home or at work that this device is in, without Tailscale.
class LocalNetwork {
  const LocalNetwork({
    required this.id,
    required this.name,
    required this.address,
    required this.prefix,
    this.isPrivate = true,
  });

  factory LocalNetwork.fromMap(Map<Object?, Object?> map) => LocalNetwork(
        id: map['id']! as String,
        name: map['name']! as String,
        address: map['address']! as String,
        prefix: map['prefix']! as int,
        isPrivate: map['private']! as bool,
      );

  /// What the system calls it, so that the owner's choice counts for this one only.
  final String id;
  final String name;

  /// The one of this device in there, and how many bits of it all have in common.
  final String address;
  final int prefix;

  /// Whether Windows lets other devices reach this one.
  final bool isPrivate;

  InternetAddress get ip => InternetAddress(address);

  int get _mask => 0xFFFFFFFF << (32 - prefix) & 0xFFFFFFFF;

  static int _number(InternetAddress a) => ByteData.sublistView(a.rawAddress).getUint32(0);

  bool contains(InternetAddress other) =>
      other.type == InternetAddressType.IPv4 && (_number(other) ^ _number(ip)) & _mask == 0;

  /// Reaches every device in here.
  InternetAddress get everyone => InternetAddress.fromRawAddress(
      (ByteData(4)..setUint32(0, _number(ip) | ~_mask & 0xFFFFFFFF)).buffer.asUint8List());

  @override
  bool operator ==(Object other) =>
      other is LocalNetwork &&
      other.id == id &&
      other.name == name &&
      other.address == address &&
      other.prefix == prefix &&
      other.isPrivate == isPrivate;

  @override
  int get hashCode => Object.hash(id, name, address, prefix, isPrivate);
}

/// What two devices that share [key] can say to each other so that nobody else learns who
/// they are. Different for each [question].
List<int> _sign(List<int> key, List<int> question) =>
    Hmac(sha256, key).convert([...utf8.encode('tailleaf search '), ...question]).bytes.sublist(0, 12);

/// Answers devices that look for this one. Home addresses change, so they have to ask.
class Beacon {
  Beacon._(this._socket, this._network);

  /// Null if no port is free.
  static Future<Beacon?> start(
    LocalNetwork network,
    List<int> ports, {
    required int port,
    required Iterable<List<int>> Function() keys,
    required bool Function() isPairing,
  }) async {
    for (final place in ports) {
      try {
        // Only Windows gives a question to everyone to those that listen at one address.
        final socket = await RawDatagramSocket.bind(
            Platform.isWindows ? network.ip : InternetAddress.anyIPv4, place,
            reuseAddress: false);
        final beacon = Beacon._(socket, network);
        socket.listen((event) {
          if (event != RawSocketEvent.read) return;
          final asked = socket.receive();
          if (asked != null) beacon._answer(asked, port, keys, isPairing);
        }, onError: (_) {});
        return beacon;
      } on SocketException {
        // Taken.
      }
    }
    return null;
  }

  final RawDatagramSocket _socket;
  final LocalNetwork _network;
  final _since = Stopwatch()..start();
  int _answers = 0;

  void _answer(Datagram asked, int port, Iterable<List<int>> Function() keys,
      bool Function() isPairing) {
    if (asked.data.length > 200 || !_network.contains(asked.address)) return;
    if (_since.elapsedMilliseconds > 1000) {
      _since.reset();
      _answers = 0;
    }
    if (++_answers > 50) return;
    try {
      final question = jsonDecode(utf8.decode(asked.data)) as Map<String, Object?>;
      final nonce = base64Decode(question['tailleaf']! as String);
      if (nonce.length != 16) return;
      _socket.send(
        utf8.encode(jsonEncode({
          'port': port,
          'pairing': isPairing(),
          'knows': [for (final key in keys().take(32)) base64Encode(_sign(key, nonce))],
        })),
        asked.address,
        asked.port,
      );
    } catch (_) {
      // Something else uses this port.
    }
  }

  void close() => _socket.close();
}

typedef Place = ({InternetAddress address, int port});

/// Asks everyone in [network] and returns the first place where somebody knows [key], or
/// without one, all that show a code now.
Future<List<Place>> search(LocalNetwork network, List<int> ports,
    {List<int>? key, Duration patience = const Duration(milliseconds: 800)}) async {
  final nonce = randomBytes(16);
  final wanted = key == null ? null : _sign(key, nonce);
  final found = <Place>[];
  final done = Completer<void>();
  final RawDatagramSocket socket;
  try {
    socket = await RawDatagramSocket.bind(network.ip, 0);
  } on SocketException {
    return found;
  }
  socket
    ..broadcastEnabled = true
    ..listen((event) {
      if (event != RawSocketEvent.read) return;
      final answer = socket.receive();
      if (answer == null || done.isCompleted || !network.contains(answer.address)) return;
      // This device knows the key as well.
      if (answer.address == network.ip) return;
      try {
        final said = jsonDecode(utf8.decode(answer.data)) as Map<String, Object?>;
        final place = (address: answer.address, port: said['port']! as int);
        if (place.port < 1 || place.port > 65535 || found.length >= 8) return;
        if (wanted == null) {
          if (said['pairing'] == true && !found.contains(place)) found.add(place);
          return;
        }
        if ((said['knows']! as List)
            .take(32)
            .any((sign) => sameSecret(base64Decode(sign as String), wanted))) {
          found.add(place);
          done.complete();
        }
      } catch (_) {
        // Not an answer.
      }
    }, onError: (_) {});
  final question = utf8.encode(jsonEncode({'tailleaf': base64Encode(nonce)}));
  void ask() {
    if (done.isCompleted) return;
    for (final port in ports) {
      try {
        socket.send(question, network.everyone, port);
      } on SocketException {
        // The network went away.
      }
    }
  }

  ask();
  // One of these packets may get lost.
  final again = Timer(patience ~/ 3, ask);
  await Future.any([done.future, Future<void>.delayed(patience)]);
  again.cancel();
  if (!done.isCompleted) done.complete();
  socket.close();
  return found;
}
