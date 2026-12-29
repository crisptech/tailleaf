import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'peer_session.dart';

/// The other side broke the rules, or is not who it should be.
class WireException implements Exception {
  const WireException(this.message);

  final String message;

  @override
  String toString() => message;
}

Uint8List randomBytes(int count) {
  final random = Random.secure();
  return Uint8List.fromList([for (var i = 0; i < count; i++) random.nextInt(256)]);
}

/// Takes the same time whatever differs.
bool sameSecret(List<int> a, List<int> b) {
  var different = a.length ^ b.length;
  for (var i = 0; i < a.length && i < b.length; i++) {
    different |= a[i] ^ b[i];
  }
  return different == 0;
}

/// The other side is Tailleaf and said no.
class Refusal extends WireException {
  const Refusal(super.message);
}

/// One connection to another device.
///
/// Tailscale encrypts it. What this adds is proof: before anything else both
/// sides show that they know the same key without sending it, and every message
/// after that carries a code that only the two of them can make.
class Wire {
  Wire(this.socket) : _chunks = StreamIterator(socket) {
    socket.setOption(SocketOption.tcpNoDelay, true);
  }

  static const _codeLength = 16;

  /// Nobody unknown may make this app reserve much memory.
  static const _helloLength = 4096;
  static const _messageLength = 64 << 20;

  final Socket socket;
  final StreamIterator<Uint8List> _chunks;
  Uint8List _rest = Uint8List(0);

  Hmac? _out, _in;
  int _sent = 0, _received = 0;

  /// When something last arrived.
  final sinceHeard = Stopwatch()..start();

  // ----------------------------------------------------------------- reading

  Future<Uint8List> _take(int count) async {
    if (_rest.length < count) {
      final all = BytesBuilder(copy: false)..add(_rest);
      while (all.length < count) {
        if (!await _chunks.moveNext()) throw const WireException('The connection was closed.');
        sinceHeard.reset();
        all.add(_chunks.current);
      }
      _rest = all.takeBytes();
    }
    final result = Uint8List.sublistView(_rest, 0, count);
    _rest = Uint8List.sublistView(_rest, count);
    return result;
  }

  Future<Uint8List> _frame(int limit) async {
    final length = ByteData.sublistView(await _take(4)).getUint32(0);
    if (length > limit) throw const WireException('That message is too long.');
    return _take(length);
  }

  Future<Message> read() async {
    final frame = await _frame(_messageLength);
    if (frame.length < _codeLength + 5) throw const WireException('That message is too short.');
    final body = Uint8List.sublistView(frame, _codeLength);
    if (!sameSecret(_code(_in!, _received++, body), Uint8List.sublistView(frame, 0, _codeLength))) {
      throw const WireException('A message was changed on its way.');
    }
    final Uint8List plain;
    if (body[0] == 1) {
      plain = Uint8List.fromList(zlib.decode(Uint8List.sublistView(body, 1)));
    } else {
      plain = Uint8List.sublistView(body, 1);
    }
    final length = ByteData.sublistView(plain).getUint32(0);
    final values = jsonDecode(utf8.decode(Uint8List.sublistView(plain, 4, 4 + length)));
    return (
      values: values as Map<String, Object?>,
      bytes: plain.length > 4 + length ? Uint8List.fromList(plain.sublist(4 + length)) : null,
    );
  }

  // ----------------------------------------------------------------- writing

  final _queue = <Uint8List>[];
  Completer<void>? _writing;

  static Uint8List _code(Hmac key, int number, Uint8List body) {
    final head = ByteData(8)..setUint64(0, number);
    final all = BytesBuilder(copy: false)
      ..add(head.buffer.asUint8List())
      ..add(body);
    return Uint8List.fromList(key.convert(all.takeBytes()).bytes.sublist(0, _codeLength));
  }

  void send(Message message) {
    final text = utf8.encode(jsonEncode(message.values));
    final plain = BytesBuilder(copy: false)
      ..add((ByteData(4)..setUint32(0, text.length)).buffer.asUint8List())
      ..add(text);
    if (message.bytes != null) plain.add(message.bytes!);
    var content = plain.takeBytes();
    var kind = 0;
    if (content.length > 400) {
      final small = zlib.encode(content);
      if (small.length < content.length) {
        content = Uint8List.fromList(small);
        kind = 1;
      }
    }
    final body = (BytesBuilder(copy: false)
          ..addByte(kind)
          ..add(content))
        .takeBytes();
    _write([_code(_out!, _sent++, body), body]);
  }

  void _write(List<Uint8List> parts) {
    final length = parts.fold(0, (sum, part) => sum + part.length);
    _queue.add((BytesBuilder(copy: false)
          ..add((ByteData(4)..setUint32(0, length)).buffer.asUint8List())
          ..add(parts.first)
          ..add(parts.length > 1 ? parts[1] : Uint8List(0)))
        .takeBytes());
    _flush();
  }

  /// Completes when everything was handed to the network.
  Future<void> flushed() => _writing?.future ?? Future.value();

  // A socket refuses more while it is being emptied, so only this writes to it.
  Future<void> _flush() async {
    if (_writing != null) return;
    final done = _writing = Completer<void>();
    try {
      while (_queue.isNotEmpty) {
        _queue.forEach(socket.add);
        _queue.clear();
        await socket.flush();
      }
    } catch (_) {
      // Reading notices that the connection is gone.
      _queue.clear();
      socket.destroy();
    }
    _writing = null;
    done.complete();
  }

  void close() {
    _queue.clear();
    socket.destroy();
  }

  // ------------------------------------------------------------------- hello

  void _hello(Map<String, Object?> values) => _write([utf8.encode(jsonEncode(values))]);

  Future<Map<String, Object?>> _heard() async {
    try {
      return jsonDecode(utf8.decode(await _frame(_helloLength))) as Map<String, Object?>;
    } on FormatException {
      throw const WireException('That is not Tailleaf.');
    } on TypeError {
      throw const WireException('That is not Tailleaf.');
    }
  }

  void _useKey(List<int> key, String nonces, {required bool dialed}) {
    final both = Hmac(sha256, key);
    Hmac from(String side) => Hmac(sha256, both.convert(utf8.encode('$side messages $nonces')).bytes);
    _out = from(dialed ? 'dialer' : 'listener');
    _in = from(dialed ? 'listener' : 'dialer');
  }

  static List<int> _proof(List<int> key, String side, String nonces, String hello) =>
      Hmac(sha256, key).convert(utf8.encode('$side proof $nonces $hello')).bytes;

  /// Introduces this device to [socket]. The caller proves itself first, so that
  /// a stranger who calls learns nothing to try keys on.
  Future<void> dial(Map<String, Object?> hello, List<int> key) async {
    final mine = base64Encode(randomBytes(24));
    _hello({...hello, 'app': 'tailleaf', 'protocol': 1, 'nonce': mine});
    final answer = await _heard();
    if (answer['refused'] case final String why) throw Refusal(why);
    final nonces = '$mine ${answer['nonce']}';
    final said = jsonEncode(hello);
    _hello({'proof': base64Encode(_proof(key, 'dialer', nonces, said))});
    final last = await _heard();
    if (last['refused'] case final String why) throw Refusal(why);
    if (!sameSecret(
        base64Decode(last['proof'] as String? ?? ''), _proof(key, 'listener', nonces, said))) {
      throw const WireException('The other device could not prove who it is.');
    }
    _useKey(key, nonces, dialed: true);
  }

  /// Answers a caller. [keyFor] gives the key for what it says, or throws to
  /// refuse. Returns what it said.
  Future<Map<String, Object?>> answer(
    List<int> Function(Map<String, Object?> hello) keyFor, {
    void Function()? onWrongKey,
  }) async {
    final hello = await _heard();
    if (hello['app'] != 'tailleaf') throw const WireException('That is not Tailleaf.');
    try {
      if (hello['protocol'] != 1) {
        throw const WireException('Both devices need the same version of Tailleaf.');
      }
      final key = keyFor(hello);
      final mine = base64Encode(randomBytes(24));
      final nonces = '${hello['nonce']} $mine';
      final said = jsonEncode({...hello}
        ..remove('app')
        ..remove('protocol')
        ..remove('nonce'));
      _hello({'nonce': mine});
      final proof = base64Decode((await _heard())['proof'] as String? ?? '');
      if (!sameSecret(proof, _proof(key, 'dialer', nonces, said))) {
        onWrongKey?.call();
        throw const WireException('That code is not right.');
      }
      _hello({'proof': base64Encode(_proof(key, 'listener', nonces, said))});
      _useKey(key, nonces, dialed: false);
      return hello;
    } on WireException catch (e) {
      _hello({'refused': e.message});
      await flushed();
      rethrow;
    }
  }
}
