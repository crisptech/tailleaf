import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// The twelve letters and digits that one device shows and the other is told.
///
/// They hold where to find the device (a Tailscale address differs from others
/// only in its last 22 bits) and a secret of 36 bits. That is enough because a
/// code works once, for ten minutes, and allows five wrong tries.
class PairingCode {
  const PairingCode._(this._place, this.secret);

  factory PairingCode.make(InternetAddress address, int portStep) {
    final random = Random.secure();
    return PairingCode._(
      (_number(address) & 0x3FFFFF) << 2 | portStep & 3,
      Uint8List.fromList([random.nextInt(16), for (var i = 0; i < 4; i++) random.nextInt(256)]),
    );
  }

  /// Null if [text] cannot be a code.
  static PairingCode? read(String text) {
    final letters = clean(text);
    if (letters.length != length) return null;
    var bits = BigInt.zero;
    for (final letter in letters.split('')) {
      bits = bits << 5 | BigInt.from(_letters.indexOf(letter));
    }
    final place = (bits >> 36).toInt();
    final secret = (bits & ((BigInt.one << 36) - BigInt.one)).toInt();
    return PairingCode._(
      place,
      Uint8List.fromList([for (var i = 4; i >= 0; i--) secret ~/ (1 << (8 * i)) & 0xFF]),
    );
  }

  static const length = 12;

  /// Without I, L, O and U, which are easily read as something else.
  static const _letters = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

  /// Only what counts, with the usual misreadings put right.
  static String clean(String text) => text
      .toUpperCase()
      .replaceAll('O', '0')
      .replaceAll(RegExp('[IL]'), '1')
      .replaceAll(RegExp('[^$_letters]'), '');

  static String group(String letters) =>
      [for (var i = 0; i < letters.length; i += 4) letters.substring(i, min(i + 4, letters.length))]
          .join('-');

  static int _number(InternetAddress address) =>
      ByteData.sublistView(address.rawAddress).getUint32(0);

  final int _place;
  final Uint8List secret;

  /// The place of the port among the ports of the app, of which only the last two
  /// bits fit in here.
  int get portStep => _place & 3;

  /// The address, on the same network as [mine].
  InternetAddress address(InternetAddress mine) {
    final number = _number(mine) & 0xFFC00000 | _place >> 2;
    return InternetAddress.fromRawAddress(
        (ByteData(4)..setUint32(0, number)).buffer.asUint8List());
  }

  /// In three groups of four.
  @override
  String toString() {
    var bits = BigInt.from(_place);
    for (final (i, byte) in secret.indexed) {
      bits = bits << (i == 0 ? 4 : 8) | BigInt.from(byte);
    }
    final letters = [
      for (var i = length - 1; i >= 0; i--) _letters[((bits >> (5 * i)) & BigInt.from(31)).toInt()],
    ];
    return group(letters.join());
  }
}
