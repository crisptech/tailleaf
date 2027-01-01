import 'dart:math';
import 'dart:typed_data';

/// Bytes that begin like a PNG or JPEG file. Nothing looks further than that before
/// a picture is drawn.
Uint8List fakePicture(int seed, {int length = 5000, bool jpeg = false, int width = 40, int height = 30}) {
  final random = Random(seed);
  final bytes = Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
  final data = ByteData.sublistView(bytes);
  if (jpeg) {
    data
      ..setUint32(0, 0xFFD8FFE0)
      ..setUint16(4, 16)
      ..setUint16(20, 0xFFC0)
      ..setUint16(22, 17)
      ..setUint16(25, height)
      ..setUint16(27, width);
  } else {
    data
      ..setUint32(0, 0x89504E47)
      ..setUint32(4, 0x0D0A1A0A)
      ..setUint32(8, 13)
      ..setUint32(12, 0x49484452)
      ..setUint32(16, width)
      ..setUint32(20, height);
  }
  return bytes;
}
