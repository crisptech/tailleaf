import 'package:flutter/widgets.dart';

import '../vault/picture_name.dart';
import 'picture_cache.dart';

/// What is drawn around the text of a line in place of its Markdown syntax.
@immutable
class LineLook {
  const LineLook({
    this.indent = 0,
    this.fontSize = 16,
    this.bullet = 0,
    this.number,
    this.checked,
    this.bars = 0,
    this.inBlock = false,
    this.opensBlock = false,
    this.closesBlock = false,
    this.rule = false,
    this.code = const [],
    this.picture,
    this.pictures,
    required this.ink,
    required this.quiet,
    required this.accent,
    required this.onAccent,
    required this.box,
    required this.line,
  });

  /// How far the text is moved in, in font sizes. Wrapped lines too.
  final double indent;
  final double fontSize;

  /// 0 for none, otherwise how deep the list item is.
  final int bullet;
  final String? number;

  /// Null if there is no tick box.
  final bool? checked;

  /// Bars of a quote.
  final int bars;

  final bool inBlock;
  final bool opensBlock;
  final bool closesBlock;
  final bool rule;

  /// Stretches of code inside the line, by character.
  final List<(int, int)> code;

  /// Drawn instead of the text, with what [pictures] has of it.
  final PictureName? picture;
  final PictureCache? pictures;

  final Color ink;
  final Color quiet;
  final Color accent;
  final Color onAccent;
  final Color box;
  final Color line;
}

/// A line of the note with the [look] that `ParagraphPainter` draws.
class LineSpan extends TextSpan {
  const LineSpan({super.style, super.children, required this.look});

  final LineLook look;
}
