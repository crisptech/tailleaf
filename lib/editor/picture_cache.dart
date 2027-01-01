import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../vault/picture_name.dart';

enum PictureState { loading, ready, missing, damaged }

/// The pictures of the notes on the screen, decoded.
///
/// Asking for one that is not here starts loading it, and listeners hear when it can
/// be drawn. Only what was drawn lately is kept, at the size it was drawn.
class PictureCache extends ChangeNotifier {
  PictureCache(this._read, {this.limit = 64 << 20});

  /// The file of a picture. Null if it is not on this device yet.
  final Future<Uint8List?> Function(PictureName name) _read;

  /// In bytes. The pictures in view are kept even if they need more.
  final int limit;

  /// Pixels of the screen for each unit of the layout.
  double pixelRatio = 1;

  static const _atOnce = 2;

  // The one drawn last is at the end.
  final _entries = <String, _Entry>{};
  final _queue = <String>[];
  int _loading = 0;
  int _frame = 0;
  bool _disposed = false;

  /// What the decoded pictures take up.
  int get bytes => _entries.values.fold(0, (sum, e) => sum + e.bytes);

  /// [name] for drawing at [size]. The image belongs to the cache.
  (PictureState, ui.Image?) get(PictureName name, ui.Size size) {
    if (_disposed) return (PictureState.loading, null);
    final entry = _entries.remove(name.path) ?? _Entry(name);
    _entries[name.path] = entry..seen = _frame;
    final width = min((size.width * pixelRatio).ceil(), name.width);
    if (width > entry.wanted) {
      entry.wanted = width;
      // A little larger than before looks the same, and a window being resized would
      // otherwise decode again at every step.
      if (entry.state != PictureState.damaged && width > entry.width * 1.2) _load(entry);
    }
    return (entry.state, entry.image);
  }

  /// Looks again for pictures that were not there, for example after a sync.
  void retry() {
    var any = false;
    for (final entry in _entries.values) {
      if (entry.state != PictureState.missing) continue;
      any = true;
      entry.wanted = 0;
    }
    if (any) notifyListeners();
  }

  /// Forgets everything, as when the notes are locked.
  void clear() {
    for (final entry in _entries.values) {
      entry.image?.dispose();
      entry.image = null;
    }
    _entries.clear();
    _queue.clear();
  }

  void _load(_Entry entry) {
    if (entry.busy || _queue.contains(entry.name.path)) return;
    _queue.add(entry.name.path);
    _next();
  }

  void _next() {
    while (_loading < _atOnce && _queue.isNotEmpty) {
      // The newest first: whoever scrolls on does not look at the older ones.
      final entry = _entries[_queue.removeLast()];
      if (entry == null) continue;
      _loading++;
      entry.busy = true;
      unawaited(_decode(entry));
    }
  }

  Future<void> _decode(_Entry entry) async {
    final width = entry.wanted;
    ui.Image? image;
    PictureState state;
    try {
      final bytes = await _read(entry.name);
      if (bytes == null) {
        state = PictureState.missing;
      } else {
        image = await decode(bytes, width);
        state = PictureState.ready;
      }
    } catch (_) {
      state = PictureState.damaged;
    }
    entry.busy = false;
    _loading--;
    if (_disposed || !identical(_entries[entry.name.path], entry)) {
      image?.dispose();
      if (!_disposed) _next();
      return;
    }
    entry.image?.dispose();
    entry
      ..image = image
      ..state = state;
    _trim();
    _next();
    notifyListeners();
  }

  /// The first picture of [bytes], [width] pixels wide or less.
  static Future<ui.Image> decode(Uint8List bytes, int width) async {
    // The codec disposes of the buffer.
    final codec = await ui.instantiateImageCodecWithSize(
      await ui.ImmutableBuffer.fromUint8List(bytes),
      getTargetSize: (w, h) =>
          width < w ? ui.TargetImageSize(width: width) : const ui.TargetImageSize(),
    );
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  /// Call before the pictures in view are drawn.
  void beginFrame() => _frame++;

  void _trim() {
    var total = bytes;
    for (final entry in [..._entries.values]) {
      if (total <= limit) return;
      if (entry.seen >= _frame || entry.busy) continue;
      total -= entry.bytes;
      entry.image?.dispose();
      _entries.remove(entry.name.path);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    clear();
    super.dispose();
  }
}

class _Entry {
  _Entry(this.name);

  final PictureName name;
  PictureState state = PictureState.loading;
  ui.Image? image;
  int wanted = 0;
  int seen = 0;
  bool busy = false;

  int get width => image?.width ?? 0;
  int get bytes => image == null ? 0 : image!.width * image!.height * 4;
}
