import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../editor/picture_cache.dart';
import '../vault/picture_name.dart';

/// One picture as large as the window, to look at closely.
class PictureView extends StatefulWidget {
  const PictureView({super.key, required this.name, required this.read});

  final PictureName name;
  final Future<Uint8List?> Function(PictureName name) read;

  static Future<void> show(
    BuildContext context,
    PictureName name,
    Future<Uint8List?> Function(PictureName name) read,
  ) =>
      Navigator.of(context).push(PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (context, _, _) => PictureView(name: name, read: read),
      ));

  @override
  State<PictureView> createState() => _PictureViewState();
}

class _PictureViewState extends State<PictureView> {
  ui.Image? _image;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    ui.Image? image;
    try {
      final bytes = await widget.read(widget.name);
      if (bytes != null) image = await PictureCache.decode(bytes, min(widget.name.width, _widest));
    } catch (_) {
      // Said below.
    }
    if (!mounted) return image?.dispose();
    setState(() {
      _image = image;
      _failed = image == null;
    });
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  void _close() => Navigator.of(context).pop();

  /// Pictures from other programs can be larger than those Tailleaf adds.
  static const _widest = 4096;

  // The same in light and dark: nothing around a picture should be brighter than it.
  static const _ground = Color(0xFF101311);
  static const _ink = Color(0xFFE4EAE6);

  @override
  Widget build(BuildContext context) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final PictureName(:width, :height) = widget.name;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _close},
      child: Focus(
        autofocus: true,
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle.light,
          child: Material(
            color: _ground,
            child: Stack(
              fit: StackFit.expand,
              children: [
                InteractiveViewer(
                  maxScale: 8,
                  child: Center(
                    child: _failed
                        ? const Text('This picture cannot be opened.',
                            style: TextStyle(color: _ink, fontSize: 14))
                        // Never larger than it is, until someone zooms in.
                        : ConstrainedBox(
                            constraints:
                                BoxConstraints(maxWidth: width / ratio, maxHeight: height / ratio),
                            child: AspectRatio(
                              aspectRatio: width / height,
                              child: Semantics(
                                image: true,
                                label: 'Picture',
                                child: RawImage(
                                  image: _image,
                                  fit: BoxFit.contain,
                                  filterQuality: FilterQuality.medium,
                                ),
                              ),
                            ),
                          ),
                  ),
                ),
                SafeArea(
                  child: Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: IconButton(
                        onPressed: _close,
                        tooltip: 'Close',
                        style: IconButton.styleFrom(
                          backgroundColor: _ground.withValues(alpha: 0.7),
                          foregroundColor: _ink,
                        ),
                        icon: const Icon(Icons.close),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
